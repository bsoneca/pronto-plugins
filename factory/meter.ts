// The factory meter service (PRONTO-3361; factory/README.md, design in meter.cue). Two listeners over one SQLite ledger (a PVC):
//   relay (METER_RELAY_PORT, the Service's port 80): what an actor's Claude Code reaches through atenet-egress. It knows the actor by the run key
//     atenet put in `Authorization` (never the real credential), prices the call before it goes out (worst case), refuses it 402 when a cap
//     would be passed, swaps in the real OAuth token (a mounted file, never logged or echoed), streams the answer through while reading its
//     usage, cuts the stream when the running total crosses a cap, and settles the call (at its usage, or at worst case when none is reported).
//   state API (METER_STATE_PORT, port 8081): the controller registers and removes a run's key and caps and reads its status (stopped, totals), and
//     keeps the attempt ledger (PRONTO-3374): opens an attempt (the run lock: one active per issue, else 409), records its moves, and stores its
//     transcripts under METER_RUNS_DIR/<runId>/. Callers are checked by TokenReview (audience factory-meter).
// What is decided is meter.js (pure, with cases); this file is the I/O. `createRelay` and `createStateApi` take their dependencies (store,
// upstream, token, TokenReview client), so the cases run them against a temporary SQLite and a fake upstream.
import type { DatabaseSync } from "node:sqlite";
import { createHash } from "node:crypto";
import { join } from "node:path";
import {
  attemptActive, betaDenied, cutDecision, errorBody, exhausted, feedStream, forwardHeaders, localAdmit, localFreeAllowed, localMaxTokens, localSettleUsage, localSpent, localStreamCut, localTokenAdmit, meter, newStream, pathAllowed, ratelimitOf, reservationFor, responseHeaders, reviewAllowed, runFromAuth, streamOutputTokens,
  runningUsd, settleCall, stateRoute, streamUsage, transcriptAllowed, transcriptsToDelete, upstreamFor, usageFromJson, validateAttemptMove, validateAttemptOpen, validateRegistration, admitCall,
} from "./meter.js";
import {
  callCount, figures, finishedRuns, getAttempt, getRatelimit, getRun, listActiveAttempts, listAttempts, markStopped, moveAttempt, open, openAttempt, registerRun, removeRunKey, reserve, runByKeyHash, runCallCounts, runTokenFigures, runTokens, settleOrphans, settleReservation,
  setRatelimit, touchAttempt, touchRunAttempt,
} from "./ledger.ts";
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

    // Where this run's call goes (PRONTO-3671), chosen before the credential is read: a run registered `upstream: "local"` never
    // asks for the Claude token, so a meter with no credential still serves one, and the real token never leaves the cluster.
    // `model` is null on a free path (no body to price), which follows the run's upstream whatever it is.
    const pick = (model: string | null): { ok: true; target: string; token: string; local: boolean } | { ok: false; status: number; error: unknown } => {
      const u = upstreamFor(run, model, rules) as { ok: boolean; status?: number; error?: unknown; url?: string; key?: string | null };
      if (!u.ok) return { ok: false, status: u.status ?? 403, error: u.error };
      if (u.key !== null) return { ok: true, target: `${u.url}${url.pathname}${url.search}`, token: u.key as string, local: true };
      let token = "";
      try {
        token = readToken().trim();
      } catch { /* none */ }
      if (token === "") return { ok: false, status: 503, error: errorBody("api_error", "the meter has no credential") };
      return { ok: true, target: `${u.url}${url.pathname}${url.search}`, token, local: false };
    };

    // What a refused local admission answers: 402 stops the run (a cap), 429 does not (too many calls at once: the actor retries).
    const refuseLocal = (v: { status: number; limiting: string | null; reason: string; stop: boolean }) => {
      if (v.stop) {
        markStopped(db, run.runId, `cap: ${v.limiting}`, iso());
        log(`meter: run=${run.runId} refused ${v.status} ${v.limiting}`);
        return json(v.status, errorBody("cap_exceeded", v.reason, { limiting: v.limiting }));
      }
      log(`meter: run=${run.runId} refused ${v.status} ${v.limiting}`);
      return new Response(JSON.stringify(errorBody("rate_limit_error", v.reason, { limiting: v.limiting })), { status: v.status, headers: { "content-type": "application/json", "retry-after": "5" } });
    };
    const isLocal = run.upstream === "local";
    const localCaps = rules.relay.local.caps;

    // A free path (count_tokens, the model list): forwarded as it is, nothing priced. On a local run it is a call like any other to the
    // Mac's server: the body-less GET is counted (calls, in flight) and held to the same limits; a POST (count_tokens carries a body
    // mlx-serve does not serve) is refused 404 as the server would, so no unmetered body is relayed to the Mac.
    if (!route.metered) {
      const up0 = pick(null);
      if (!up0.ok) return json(up0.status, up0.error);
      const { target, token, local } = up0;
      const hasBody = req.method !== "GET" && req.method !== "HEAD";
      let freeId: number | null = null;
      if (local) {
        if (!localFreeAllowed(req.method)) return json(404, errorBody("not_found_error", "not found"));
        const counts = runCallCounts(db, run.runId);
        const v = localAdmit({ calls: counts.settled, inflight: counts.inflight }, localCaps);
        if (!v.admitted) return refuseLocal(v);
        freeId = reserve(db, run, 0, null, url.pathname, iso());
      }
      const settleFree = (status: number | null, error: string | null) => {
        if (freeId === null) return;
        settleReservation(db, freeId, { usd: 0, source: "none", status, error, usage: null }, iso());
        freeId = null;
        const spent = localSpent(runTokens(db, run.runId), localCaps);
        if (spent) markStopped(db, run.runId, `cap: ${spent}`, iso());
      };
      let up: Response;
      try {
        up = await fetchUpstream(target, { method: req.method, headers: forwardHeaders([...req.headers], token, rules), body: hasBody ? req.body : undefined, signal: req.signal, ...(hasBody ? { duplex: "half" } : {}) } as unknown as RequestInit);
      } catch {
        settleFree(null, "upstream unreachable");
        return json(502, errorBody("api_error", "the model API is unreachable"));
      }
      setRatelimit(db, ratelimitOf([...up.headers], rules));
      // A local run's answer is passed through as it is: there is no credential to redact, and redacting the run's own key or the
      // word "local" out of it would corrupt the answer.
      const redact = local ? (t: string) => t : (t: string) => t.split(token).join("[redacted]");
      try {
        const text = redact(await up.text());
        settleFree(up.status, up.ok ? null : `upstream status ${up.status}`);
        return new Response(text, { status: up.status, headers: responseHeaders([...up.headers], rules) });
      } catch {
        settleFree(up.status, "answer body failed");
        return json(502, errorBody("api_error", "the model API's answer could not be read"));
      }
    }

    // A local run's body is held to its own, smaller limit (read whatever `content-length` said or did not).
    const buf = await readLimited(req, isLocal ? Math.min(localCaps.maxBodyBytes, rules.relay.maxBodyBytes) : rules.relay.maxBodyBytes);
    if (!buf) return json(413, errorBody("request_too_large", "the request body is too large"));
    const text = dec.decode(buf);
    const res = reservationFor(text, buf.length, undefined, null, rules);
    if (!res.ok) return json(res.status ?? 400, res.error);
    const model = res.model as string;
    const worst = res.worst as number;

    const up0 = pick(model);
    if (!up0.ok) return json(up0.status, up0.error);
    const { target, token, local } = up0;
    const redact = local ? (t: string) => t : (t: string) => t.split(token).join("[redacted]");

    // A local call costs no dollars, so its dollar reservation is zero and the dollar caps never bind it: the run's own limits bound it
    // instead (PRONTO-3671): `max_tokens` (asked for, and within `caps.maxTokens`), calls and calls in flight, and the output tokens the
    // call may produce, reserved against `caps.outputTokens` with those of the calls in flight.
    let maxTokens: number | null = null;
    let room = 0;
    if (local) {
      const mt = localMaxTokens(text, localCaps);
      if (!mt.ok) return json(mt.status as number, mt.error);
      maxTokens = mt.maxTokens as number;
      const counts = runCallCounts(db, run.runId);
      const v = localAdmit({ calls: counts.settled, inflight: counts.inflight }, localCaps);
      if (!v.admitted) return refuseLocal(v);
      const tk = runTokenFigures(db, run.runId);
      const ta = localTokenAdmit({ settled: tk.settled, reserved: tk.reserved, maxTokens }, localCaps);
      if (!ta.admitted) return refuseLocal({ status: ta.status, limiting: ta.limiting, reason: ta.reason, stop: true });
      room = ta.room;
    }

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
    const id = reserve(db, run, worst, model, url.pathname, iso(), maxTokens);

    let done = false;
    // `free`: a failed request (the API answered non-2xx, or never answered) is not billed, so it settles at nothing; every other call with no usage settles at worst case.
    const settle = (usage: ReturnType<typeof streamUsage>, status: number | null, error: string | null, free = false) => {
      if (done) return;
      done = true;
      const s = free && !usage ? { usd: 0, source: "none" } : settleCall({ usage, model, worst });
      // A local call whose server reported no usage settles as all of its `max_tokens` spent (a failed request, which produced nothing, as none).
      const u = local && !free ? localSettleUsage(usage, maxTokens as number) : usage;
      const call: CallRecord = { usd: s.usd, source: s.source as "usage" | "worst" | "none", status, error, usage: u ? { input: u.input, output: u.output, cacheRead: u.cacheRead, cache5m: u.cache5m, cache1h: u.cache1h } : null };
      settleReservation(db, id, call, iso());
      const spent = local ? localSpent(runTokens(db, run.runId), rules.relay.local.caps) : exhausted({ settled: figures(db, run, weekFrom()).settled, caps: run.caps });
      if (spent) markStopped(db, run.runId, `cap: ${spent}`, iso());
      log(`meter: run=${run.runId} status=${status ?? "none"} usd=${s.usd} source=${s.source}`);
    };

    let up: Response;
    try {
      up = await fetchUpstream(target, { method: req.method, headers: forwardHeaders([...req.headers], token, rules), body: buf as unknown as BodyInit, signal: req.signal } as RequestInit);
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
            // A local stream is cut once its output passes the room it was admitted with (its tokens against the run's cap), a Claude one when
            // its running cost passes a dollar cap.
            const c = local
              ? (localStreamCut({ outputTokens: streamOutputTokens(st, rules), room }) ? { cut: true, scope: "outputTokens" } : { cut: false, scope: null })
              : cutDecision({ running: runningUsd(st, model, undefined, null, rules), settled: base.settled, inflight: base.inflight, caps: run.caps });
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
  /** Where an attempt's transcripts are kept, one folder per run (the state volume's `runsDir`). */
  runsDir?: string;
  now?: () => Date;
  rules?: Rules;
}

/** Every file's bytes under the runs folder (one level of run folders), temporary files included: what the store has taken of its budget. */
export function storedBytes(runsDir: string): number {
  let total = 0;
  try {
    for (const d of Deno.readDirSync(runsDir)) {
      if (!d.isDirectory) continue;
      for (const f of Deno.readDirSync(join(runsDir, d.name))) if (f.isFile) total += Deno.statSync(join(runsDir, d.name, f.name)).size;
    }
  } catch { /* no folder yet */ }
  return total;
}

/**
 * The retention sweep (meter.cue `attempts.transcripts`): deletes the transcript folders of finished attempts past `retainDays` or past the newest
 * `retainAttempts` (meter.js `transcriptsToDelete`), and any temporary file older than `tmpGraceS`. Returns the run ids whose folders went.
 */
export function sweepTranscripts(db: DatabaseSync, runsDir: string, now: Date = new Date(), rules: Rules = meter): string[] {
  const doomed = transcriptsToDelete(finishedRuns(db), now.toISOString(), rules);
  const gone: string[] = [];
  for (const runId of doomed) {
    // a run id is a validated pattern: no separator can be in it
    if (!/^[a-z0-9][a-z0-9-]{7,62}$/.test(runId)) continue;
    try {
      Deno.removeSync(join(runsDir, runId), { recursive: true });
      gone.push(runId);
    } catch { /* none stored */ }
  }
  try {
    for (const d of Deno.readDirSync(runsDir)) {
      if (!d.isDirectory) continue;
      for (const f of Deno.readDirSync(join(runsDir, d.name))) {
        if (f.isFile && f.name.endsWith(".tmp") && now.getTime() - Deno.statSync(join(runsDir, d.name, f.name)).mtime!.getTime() > rules.attempts.transcripts.tmpGraceS * 1000) {
          Deno.removeSync(join(runsDir, d.name, f.name));
        }
      }
    }
  } catch { /* no folder yet */ }
  return gone;
}

/** The state API's request handler. */
export function createStateApi(deps: StateDeps): (req: Request) => Promise<Response> {
  const { db, tokenReview } = deps;
  const rules = deps.rules ?? meter;
  const now = deps.now ?? (() => new Date());
  const runsDir = deps.runsDir ?? rules.deploy.stateVolume.runsDir;

  const attemptJson = (a: NonNullable<ReturnType<typeof getAttempt>>) => ({ ...a, active: a.state !== null && attemptActive(a.state, rules) });
  const dirOf = (runId: string) => join(runsDir, runId);
  const filesOf = (runId: string): Record<string, number> => {
    const out: Record<string, number> = {};
    try {
      for (const e of Deno.readDirSync(dirOf(runId))) {
        if (e.isFile && new RegExp(rules.attempts.transcripts.name).test(e.name)) out[e.name] = Deno.statSync(join(dirOf(runId), e.name)).size;
      }
    } catch { /* no folder yet */ }
    return out;
  };

  /** The attempt routes (PRONTO-3374): open (the run lock), list, get, transition, heartbeat and the transcripts. The caller was reviewed already. */
  async function attemptRoutes(route: NonNullable<ReturnType<typeof stateRoute>>, req: Request): Promise<Response> {
    const at = now().toISOString();
    // A JSON body is read counting its bytes, like every other body here: past `fields.body` it is 413, whatever it declared.
    const readJson = async (): Promise<{ big: true } | { big: false; value: unknown }> => {
      const buf = await readLimited(req, rules.attempts.fields.body);
      if (!buf) return { big: true };
      try {
        return { big: false, value: JSON.parse(dec.decode(buf)) };
      } catch {
        return { big: false, value: null };
      }
    };
    const tooBig = () => json(413, errorBody("request_too_large", `a request body may be at most ${rules.attempts.fields.body} bytes`));
    if (route.name === "attemptOpen") {
      const body = await readJson();
      if (body.big) return tooBig();
      const v = validateAttemptOpen(body.value, rules);
      if (!v.ok || !v.attempt) return json(v.status ?? 400, v.error);
      const r = openAttempt(db, v.attempt, at);
      if (r.result === "same") return json(200, { ...attemptJson(r.attempt), takenOver: null });
      if (r.result === "held") {
        const h = r.attempt;
        return json(409, errorBody("invalid_request_error", `${h.key} already has an attempt in progress (n=${h.n}, ${h.state})`, { active: { n: h.n, state: h.state, runId: h.runId, kind: h.kind, started: h.started } }));
      }
      return json(201, { ...attemptJson(r.attempt), takenOver: r.takenOver });
    }
    if (route.name === "attemptsActive") return json(200, { attempts: listActiveAttempts(db).map(attemptJson) });
    const issue = route.issue as string;
    if (route.name === "attemptList") return json(200, { attempts: listAttempts(db, issue).map(attemptJson) });
    const n = route.n as number;
    const have = getAttempt(db, issue, n);
    if (!have || have.state === null) return json(404, errorBody("not_found_error", "no such attempt"));
    if (route.name === "attemptGet") return json(200, attemptJson(have));
    if (route.name === "attemptHeartbeat") {
      return touchAttempt(db, issue, n, at) ? new Response(null, { status: 204 }) : json(409, errorBody("invalid_request_error", `the attempt is ${have.state}, which is final`));
    }
    if (route.name === "attemptTransition") {
      const body = await readJson();
      if (body.big) return tooBig();
      const v = validateAttemptMove(body.value, rules);
      if (!v.ok || !v.to) return json(v.status ?? 400, v.error);
      const m = moveAttempt(db, issue, n, v.to, v.fields ?? {}, at);
      if (m.result === "refused") return json(m.status, { ...(m.error as object), state: m.attempt.state });
      if (m.result === "unknown") return json(404, errorBody("not_found_error", "no such attempt"));
      return json(200, attemptJson(m.attempt));
    }
    // transcripts
    const runId = have.runId as string;
    const name = route.file as string;
    if (route.name === "transcriptGet") {
      try {
        return new Response(Deno.readFileSync(join(dirOf(runId), name)), { status: 200, headers: { "content-type": "application/octet-stream" } });
      } catch {
        return json(404, errorBody("not_found_error", "no such transcript"));
      }
    }
    if (!attemptActive(have.state as string, rules)) return json(409, errorBody("invalid_request_error", `the attempt is ${have.state}, which is final`));
    const max = rules.attempts.transcripts.maxBytes;
    const buf = await readLimited(req, max);
    if (!buf) return json(413, errorBody("request_too_large", `a transcript may be at most ${max} bytes`));
    const existing = filesOf(runId);
    const ok = transcriptAllowed(name, buf.length, existing, rules, storedBytes(runsDir)) as { ok: boolean; status?: number; error?: unknown };
    if (!ok.ok) return json(ok.status ?? 400, ok.error);
    // Written whole beside its name and renamed over it: a reader never sees half a transcript. The dot keeps the temporary out of `filesOf`; a write that
    // fails (a full disk) removes it, so a failed upload leaves nothing behind.
    const tmp = join(dirOf(runId), `.${name}.${crypto.randomUUID()}.tmp`);
    try {
      Deno.mkdirSync(dirOf(runId), { recursive: true, mode: 0o700 });
      Deno.writeFileSync(tmp, buf, { mode: 0o600 });
      Deno.renameSync(tmp, join(dirOf(runId), name));
    } catch {
      try { Deno.removeSync(tmp); } catch { /* never written */ }
      return json(507, errorBody("api_error", "the transcript could not be stored"));
    }
    touchAttempt(db, issue, n, at);
    return json(Object.hasOwn(existing, name) ? 200 : 201, { name, bytes: buf.length });
  }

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
      const r = registerRun(db, { runId: run.runId, issue: run.issue, keyHash: sha256(run.key), upstream: run.upstream, caps: run.caps }, now().toISOString());
      if (r === "conflict") return json(409, errorBody("invalid_request_error", "the run or its key is already registered"));
      // A run's upstream is bound when it registers: a second registration of the same run for the other upstream is refused, so
      // a controller that changed its mind mid-flight cannot move a run's calls to the other API (PRONTO-3671).
      if (r === "upstream") return json(409, errorBody("invalid_request_error", "the run is already registered for another upstream"));
      return json(r === "created" ? 201 : 200, { runId: run.runId });
    }
    if (route.name.startsWith("attempt") || route.name.startsWith("transcript")) return await attemptRoutes(route, req);
    if (route.name === "remove") {
      return removeRunKey(db, route.runId as string, now().toISOString()) ? new Response(null, { status: 204 }) : json(404, errorBody("not_found_error", "no such run key"));
    }
    const run = getRun(db, route.runId as string);
    if (!run) return json(404, errorBody("not_found_error", "no such run"));
    // The controller polls its run's status while it lives: that is a sign of life for the attempt holding the run's lock.
    touchRunAttempt(db, run.runId, now().toISOString());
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
  const runsDir = env("METER_RUNS_DIR", meter.deploy.stateVolume.runsDir);
  const relay = createRelay({ db, fetchUpstream: (u, i) => fetch(u, i), readToken: () => Deno.readTextFileSync(tokenFile), log });
  const state = createStateApi({ db, tokenReview: kubeTokenReview(), runsDir });
  const guard = (h: (r: Request) => Promise<Response>) => async (r: Request) => {
    try {
      return await h(r);
    } catch (e) {
      console.error(`meter: handler failed: ${(e as Error).name}`);
      return json(500, errorBody("api_error", "the meter failed"));
    }
  };
  const sweep = () => {
    try {
      const gone = sweepTranscripts(db, runsDir);
      if (gone.length > 0) console.error(`meter: transcripts of ${gone.length} finished attempt(s) past retention deleted`);
    } catch (e) {
      console.error(`meter: transcript sweep failed: ${(e as Error).name}`);
    }
  };
  sweep();
  const sweeper = setInterval(sweep, meter.attempts.transcripts.sweepEveryS * 1000);
  const a = Deno.serve({ port: Number(env("METER_RELAY_PORT", String(meter.deploy.relayPort))), hostname: "0.0.0.0" }, guard(relay));
  const b = Deno.serve({ port: Number(env("METER_STATE_PORT", String(meter.deploy.statePort))), hostname: "0.0.0.0" }, guard(state));
  const stop = () => {
    clearInterval(sweeper);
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
