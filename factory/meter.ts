// The factory meter service (PRONTO-3361; factory/README.md, design in meter.cue). Two listeners over one SQLite ledger (a PVC):
//   relay (METER_RELAY_PORT, the Service's port 80): what an actor's Claude Code reaches through atenet-egress. It knows the actor by the run key
//     atenet put in `Authorization` (never the real credential), prices the call before it goes out (worst case), refuses it 402 when a cap
//     would be passed, swaps in the real OAuth token (a mounted file, never logged or echoed), streams the answer through while reading its
//     usage, cuts the stream when the running total crosses a cap, and settles the call (at its usage, or at worst case when none is reported).
//   state API (METER_STATE_PORT, port 8081): the controller registers and removes a run's key and caps and reads its status (stopped, totals).
//     Callers are checked by TokenReview (audience factory-meter).
// What is decided is meter.js (pure, with cases); this file is the I/O. `createRelay` and `createStateApi` take their dependencies (store,
// upstream, token, TokenReview client), so the cases run them against a temporary SQLite and a fake upstream.
import type { DatabaseSync } from "node:sqlite";
import { createHash } from "node:crypto";
import {
  betaDenied, cutDecision, errorBody, exhausted, feedStream, forwardHeaders, meter, newStream, pathAllowed, ratelimitOf, reservationFor, responseHeaders, reviewAllowed, runFromAuth,
  runningUsd, settleCall, stateRoute, streamUsage, usageFromJson, validateRegistration, admitCall,
} from "./meter.js";
import { callCount, figures, getRatelimit, getRun, markStopped, open, registerRun, removeRunKey, reserve, runByKeyHash, settleOrphans, settleReservation, setRatelimit } from "./ledger.ts";
import type { CallRecord } from "./ledger.ts";

type Rules = typeof meter;

export interface RelayDeps {
  db: DatabaseSync;
  /** Sends the forwarded request (fetch in the service; a fake in the cases). */
  fetchUpstream: (url: string, init: RequestInit) => Promise<Response>;
  /** The real credential, read when a call needs it (a mounted file, so a rotated Secret is seen); throws or returns "" when there is none. */
  readToken: () => string;
  now?: () => Date;
  rules?: Rules;
  log?: (line: string) => void;
}

const enc = new TextEncoder();
const dec = new TextDecoder();

const sha256 = (s: string) => createHash("sha256").update(s).digest("hex");
const bearer = (h: string | null) => /^bearer +(\S+)$/i.exec((h ?? "").trim())?.[1] ?? null;
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

/** A request body read whole, counting its bytes as they arrive: null once it passes `max` (whatever `content-length` said or did not). */
async function readLimited(req: Request, max: number): Promise<Uint8Array | null> {
  if (Number(req.headers.get("content-length") ?? 0) > max) return null;
  if (!req.body) return new Uint8Array();
  const parts: Uint8Array[] = [];
  let total = 0;
  const reader = req.body.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > max) {
      await reader.cancel().catch(() => {});
      return null;
    }
    parts.push(value);
  }
  const out = new Uint8Array(total);
  let at = 0;
  for (const p of parts) {
    out.set(p, at);
    at += p.length;
  }
  return out;
}

/** The relay's request handler. */
export function createRelay(deps: RelayDeps): (req: Request) => Promise<Response> {
  const { db, fetchUpstream, readToken } = deps;
  const rules = deps.rules ?? meter;
  const now = deps.now ?? (() => new Date());
  const log = deps.log ?? (() => {});
  const iso = () => now().toISOString();
  const weekFrom = () => new Date(now().getTime() - rules.relay.weekDays * 86_400_000).toISOString();

  return async (req: Request): Promise<Response> => {
    const url = new URL(req.url);
    const route = pathAllowed(url.pathname, req.method, rules) as { allowed: boolean; route: string | null; metered?: boolean; status?: number };
    if (!route.allowed) return json(403, errorBody("permission_error", "this path is not served"));
    if (route.route === "local") return new Response(null, { status: route.status ?? 200 });

    const key = bearer(req.headers.get("authorization"));
    const hash = key ? sha256(key) : null;
    const known = hash ? runByKeyHash(db, hash) : null;
    const auth = runFromAuth(hash ? `Bearer ${hash}` : null, known && hash ? { [hash]: known } : {});
    if (!auth.ok) return json(auth.status, errorBody("permission_error", "unknown run key"));
    const run = auth.run as NonNullable<typeof known>;
    if (run.stopped) return json(402, errorBody("cap_exceeded", `run is stopped: ${run.stopReason ?? "stopped"}`, { limiting: null }));

    const denied = betaDenied(req.headers.get("anthropic-beta"), rules);
    if (denied.length) return json(403, errorBody("permission_error", `anthropic-beta feature not allowed: ${denied.join(", ")}`));

    let token = "";
    try {
      token = readToken().trim();
    } catch { /* none */ }
    if (token === "") return json(503, errorBody("api_error", "the meter has no credential"));
    const target = `${rules.relay.upstream}${url.pathname}${url.search}`;
    const redact = (t: string) => t.split(token).join("[redacted]");

    // A free path (count_tokens, the model list): forwarded as it is, nothing reserved.
    if (!route.metered) {
      const hasBody = req.method !== "GET" && req.method !== "HEAD";
      let up: Response;
      try {
        up = await fetchUpstream(target, { method: req.method, headers: forwardHeaders([...req.headers], token, rules), body: hasBody ? req.body : undefined, ...(hasBody ? { duplex: "half" } : {}) } as unknown as RequestInit);
      } catch {
        return json(502, errorBody("api_error", "the model API is unreachable"));
      }
      setRatelimit(db, ratelimitOf([...up.headers], rules));
      try {
        return new Response(redact(await up.text()), { status: up.status, headers: responseHeaders([...up.headers], rules) });
      } catch {
        return json(502, errorBody("api_error", "the model API's answer could not be read"));
      }
    }

    const buf = await readLimited(req, rules.relay.maxBodyBytes);
    if (!buf) return json(413, errorBody("request_too_large", "the request body is too large"));
    const text = dec.decode(buf);
    const res = reservationFor(text, buf.length, undefined, null, rules);
    if (!res.ok) return json(res.status ?? 400, res.error);
    const model = res.model as string;
    const worst = res.worst as number;

    // Admission and reservation in one synchronous stretch: calls on one event loop cannot interleave between the sums and the insert.
    const wf = weekFrom();
    const before = figures(db, run, wf);
    const verdict = admitCall({ settled: before.settled, inflight: before.inflight, worst, caps: run.caps });
    if (!verdict.admitted) {
      // A call that cannot fit under a cap is a run that cannot go on: mark it stopped so the controller's watcher ends it (exit 5), not as a Claude failure.
      markStopped(db, run.runId, `cap: ${verdict.limiting}`, iso());
      log(`meter: run=${run.runId} refused 402 ${verdict.limiting}`);
      return json(402, errorBody("cap_exceeded", verdict.reason, { limiting: verdict.limiting }));
    }
    const id = reserve(db, run, worst, model, url.pathname, iso());

    let done = false;
    // `free`: a failed request (the API answered non-2xx, or never answered) is not billed, so it settles at nothing; every other call with no usage settles at worst case.
    const settle = (usage: ReturnType<typeof streamUsage>, status: number | null, error: string | null, free = false) => {
      if (done) return;
      done = true;
      const s = free && !usage ? { usd: 0, source: "none" } : settleCall({ usage, model, worst });
      const call: CallRecord = { usd: s.usd, source: s.source as "usage" | "worst" | "none", status, error, usage: usage ? { input: usage.input, output: usage.output, cacheRead: usage.cacheRead, cache5m: usage.cache5m, cache1h: usage.cache1h } : null };
      settleReservation(db, id, call, iso());
      const spent = exhausted({ settled: figures(db, run, weekFrom()).settled, caps: run.caps });
      if (spent) markStopped(db, run.runId, `cap: ${spent}`, iso());
      log(`meter: run=${run.runId} status=${status ?? "none"} usd=${s.usd} source=${s.source}`);
    };

    let up: Response;
    try {
      up = await fetchUpstream(target, { method: req.method, headers: forwardHeaders([...req.headers], token, rules), body: buf as unknown as BodyInit } as RequestInit);
    } catch {
      settle(null, null, "upstream unreachable");
      return json(502, errorBody("api_error", "the model API is unreachable"));
    }
    setRatelimit(db, ratelimitOf([...up.headers], rules));
    const headers = responseHeaders([...up.headers], rules);

    if (!up.ok) {
      let body: string;
      try {
        body = redact(await up.text());
      } catch {
        settle(null, up.status, `upstream status ${up.status}`, true);
        return json(502, errorBody("api_error", "the model API's answer could not be read"));
      }
      settle(null, up.status, `upstream status ${up.status}`, true);
      return new Response(body, { status: up.status, headers });
    }
    if (!(up.headers.get("content-type") ?? "").includes("text/event-stream") || !up.body) {
      let body: string;
      try {
        body = redact(await up.text());
      } catch {
        settle(null, up.status, "answer body failed");
        return json(502, errorBody("api_error", "the model API's answer could not be read"));
      }
      const usage = usageFromJson(body);
      settle(usage, up.status, usage ? null : "no usage reported");
      return new Response(body, { status: up.status, headers });
    }

    // A stream: passed through chunk by chunk while its usage is read; cut when the running total passes a cap.
    const st = newStream();
    const sd = new TextDecoder();
    const reader = up.body.getReader();
    // Only whole events go to the client (the rest waits for its blank line), so a cut never leaves half an event before the error event.
    let pending = "";
    const eventEnd = (t: string) => {
      const a = t.lastIndexOf("\n\n");
      const b = t.lastIndexOf("\r\n\r\n");
      return Math.max(a < 0 ? 0 : a + 2, b < 0 ? 0 : b + 4);
    };
    let base = figures(db, run, wf, id);
    let baseAt = Date.now();
    const out = new ReadableStream<Uint8Array>({
      // Reads until it has a whole event to hand over (a pull that enqueued nothing would not be called again), or the stream is over or cut.
      async pull(ctrl) {
        try {
          for (;;) {
            const { done: end, value } = await reader.read();
            if (end) {
              if (pending) ctrl.enqueue(enc.encode(pending));
              const usage = streamUsage(st);
              settle(usage, up.status, usage ? null : "stream ended without usage");
              ctrl.close();
              return;
            }
            const text = sd.decode(value, { stream: true });
            feedStream(st, text);
            pending += text;
            if (Date.now() - baseAt > 1000) {
              base = figures(db, run, weekFrom(), id);
              baseAt = Date.now();
            }
            const c = cutDecision({ running: runningUsd(st, model, undefined, null, rules), settled: base.settled, inflight: base.inflight, caps: run.caps });
            if (c.cut) {
              markStopped(db, run.runId, `cap: ${c.scope}`, iso());
              ctrl.enqueue(enc.encode(`event: error\ndata: ${JSON.stringify(errorBody("permission_error", "the meter stopped this run: a spend cap was reached"))}\n\n`));
              ctrl.close();
              await reader.cancel().catch(() => {});
              settle(streamUsage(st), up.status, `stream cut: ${c.scope} cap`);
              return;
            }
            const upTo = eventEnd(pending);
            if (upTo > 0) {
              ctrl.enqueue(enc.encode(pending.slice(0, upTo)));
              pending = pending.slice(upTo);
              return;
            }
          }
        } catch (e) {
          settle(streamUsage(st), up.status, "stream failed");
          ctrl.error(e);
        }
      },
      async cancel(reason) {
        await reader.cancel(reason).catch(() => {});
        const usage = streamUsage(st);
        settle(usage, up.status, usage ? null : "client closed the stream");
      },
    });
    return new Response(out, { status: up.status, headers });
  };
}

/** A TokenReview answer: what the Kubernetes API returns for a token (`status.authenticated`, `status.user`, `status.audiences`). */
export type TokenReviewClient = (token: string, audience: string) => Promise<unknown>;

export interface StateDeps {
  db: DatabaseSync;
  tokenReview: TokenReviewClient;
  now?: () => Date;
  rules?: Rules;
}

/** The state API's request handler. */
export function createStateApi(deps: StateDeps): (req: Request) => Promise<Response> {
  const { db, tokenReview } = deps;
  const rules = deps.rules ?? meter;
  const now = deps.now ?? (() => new Date());

  return async (req: Request): Promise<Response> => {
    const token = bearer(req.headers.get("authorization"));
    if (!token) return json(401, errorBody("authentication_error", "a ServiceAccount token is required"));
    let review: unknown;
    try {
      review = await tokenReview(token, rules.state.audience);
    } catch {
      return json(503, errorBody("api_error", "the token could not be reviewed"));
    }
    if (!reviewAllowed(review, rules)) return json(403, errorBody("permission_error", "this caller may not use the state API"));

    const url = new URL(req.url);
    const route = stateRoute(req.method, url.pathname, rules);
    if (!route) return json(404, errorBody("not_found_error", "no such route"));

    if (route.name === "register") {
      let body: unknown;
      try {
        body = await req.json();
      } catch {
        body = null;
      }
      const v = validateRegistration(body, rules);
      if (!v.ok || !v.run) return json(v.status ?? 400, v.error);
      const run = v.run;
      const r = registerRun(db, { runId: run.runId, issue: run.issue, keyHash: sha256(run.key), caps: run.caps }, now().toISOString());
      if (r === "conflict") return json(409, errorBody("invalid_request_error", "the run or its key is already registered"));
      return json(r === "created" ? 201 : 200, { runId: run.runId });
    }
    if (route.name === "remove") {
      return removeRunKey(db, route.runId as string, now().toISOString()) ? new Response(null, { status: 204 }) : json(404, errorBody("not_found_error", "no such run key"));
    }
    const run = getRun(db, route.runId as string);
    if (!run) return json(404, errorBody("not_found_error", "no such run"));
    const wf = new Date(now().getTime() - rules.relay.weekDays * 86_400_000).toISOString();
    const f = figures(db, run, wf);
    return json(200, {
      runId: run.runId, issue: run.issue, caps: run.caps, stopped: run.stopped, stopReason: run.stopReason, stoppedAt: run.stoppedAt,
      keyRemoved: run.removed !== null, settled: f.settled, inflight: f.inflight, calls: callCount(db, run.runId), ratelimit: getRatelimit(db),
    });
  };
}

/** The in-cluster TokenReview client: the meter's own ServiceAccount token asks the API server, over the cluster CA. */
export function kubeTokenReview(
  { api = "https://kubernetes.default.svc", dir = "/var/run/secrets/kubernetes.io/serviceaccount" }: { api?: string; dir?: string } = {},
): TokenReviewClient {
  let client: Deno.HttpClient | null = null;
  return async (token, audience) => {
    client ??= Deno.createHttpClient({ caCerts: [Deno.readTextFileSync(`${dir}/ca.crt`)] });
    const own = Deno.readTextFileSync(`${dir}/token`).trim();
    const r = await fetch(`${api}/apis/authentication.k8s.io/v1/tokenreviews`, {
      method: "POST",
      headers: { authorization: `Bearer ${own}`, "content-type": "application/json" },
      body: JSON.stringify({ apiVersion: "authentication.k8s.io/v1", kind: "TokenReview", spec: { token, audiences: [audience] } }),
      client,
    });
    if (!r.ok) throw new Error(`TokenReview answered ${r.status}`);
    return await r.json();
  };
}

/** The service: `deno run meter.ts` with METER_RELAY_PORT, METER_STATE_PORT, METER_DB and METER_CLAUDE_TOKEN_FILE. */
export async function main(): Promise<number> {
  const env = (k: string, d?: string) => Deno.env.get(k) ?? d ?? (() => { throw new Error(`${k} is required`); })();
  const dbPath = env("METER_DB", meter.deploy.stateVolume.db);
  const tokenFile = env("METER_CLAUDE_TOKEN_FILE");
  const db = open(dbPath);
  const orphans = settleOrphans(db, new Date().toISOString());
  if (orphans > 0) console.error(`meter: settled ${orphans} call(s) left in flight by a restart, at worst case`);
  const log = (l: string) => console.error(l);
  const relay = createRelay({ db, fetchUpstream: (u, i) => fetch(u, i), readToken: () => Deno.readTextFileSync(tokenFile), log });
  const state = createStateApi({ db, tokenReview: kubeTokenReview() });
  const guard = (h: (r: Request) => Promise<Response>) => async (r: Request) => {
    try {
      return await h(r);
    } catch (e) {
      console.error(`meter: handler failed: ${(e as Error).name}`);
      return json(500, errorBody("api_error", "the meter failed"));
    }
  };
  const a = Deno.serve({ port: Number(env("METER_RELAY_PORT", String(meter.deploy.relayPort))), hostname: "0.0.0.0" }, guard(relay));
  const b = Deno.serve({ port: Number(env("METER_STATE_PORT", String(meter.deploy.statePort))), hostname: "0.0.0.0" }, guard(state));
  const stop = () => {
    a.shutdown().then(() => b.shutdown()).then(() => {
      db.close();
      Deno.exit(0);
    });
  };
  Deno.addSignalListener("SIGTERM", stop);
  Deno.addSignalListener("SIGINT", stop);
  await Promise.all([a.finished, b.finished]);
  return 0;
}

if (import.meta.main) Deno.exit(await main());
