// What the meter service's cases call (tests/unit/factory_meter_service.cue, namespace `factoryrun`): the relay and the state API run over a
// temporary SQLite ledger, with a fake upstream and a fake TokenReview. Every token, key and amount is an invented placeholder.
import { createHash } from 'node:crypto';
import { attemptMove, exitState, meter, transcriptAllowed, transcriptNameOf, transcriptsToDelete } from '../../factory/meter.js';
import { StateClient } from '../../factory/state.ts';
import { meterImagePending, meterManifests } from '../../factory/substrate.js';
import { open, registerRun, reserve } from '../../factory/ledger.ts';
import { createRelay, createStateApi, sweepTranscripts } from '../../factory/meter.ts';

const enc = new TextEncoder();
const sha = (s) => createHash('sha256').update(s).digest('hex');
const NOW = new Date('2026-12-10T15:00:00Z');

/** An upstream answer from its spec: `json` (a body), `sse` (events, sent in chunks of `chunk` characters), `error` (a status and a body) or `throw`. */
function upstreamAnswer(spec, token) {
  // `plain`: an answer with none of Anthropic's headers, as the local model server's is (no rate limit, no organization id).
  const headers = spec.plain ? { 'x-other': 'dropped', 'request-id': 'req_local' } : { 'anthropic-ratelimit-unified-5h-utilization': '0.42', 'anthropic-ratelimit-unified-status': 'allowed', 'x-other': 'dropped', 'anthropic-organization-id': 'org-secret', 'request-id': 'req_1' };
  const leak = spec.leak ? ` ${token}` : '';
  if (spec.kind === 'throw') throw new Error('connection refused');
  if (spec.kind === 'bodyfail') {
    const body = new ReadableStream({ pull(c) { c.error(new Error('connection reset')); } });
    return new Response(body, { status: spec.status ?? 200, headers: { ...headers, 'content-type': 'application/json' } });
  }
  if (spec.kind === 'error') return new Response(JSON.stringify({ type: 'error', error: { type: 'overloaded_error', message: `overloaded${leak}` } }), { status: spec.status ?? 529, headers: { ...headers, 'content-type': 'application/json' } });
  if (spec.kind === 'json') return new Response(JSON.stringify({ ...spec.body, note: leak }), { status: 200, headers: { ...headers, 'content-type': 'application/json' } });
  const text = spec.events.map((e) => `event: ${e.type}\ndata: ${JSON.stringify(e)}\n\n`).join('');
  const size = spec.chunk ?? text.length;
  const parts = [];
  for (let i = 0; i < text.length; i += size) parts.push(enc.encode(text.slice(i, i + size)));
  const body = new ReadableStream({
    pull(c) {
      const p = parts.shift();
      if (p) c.enqueue(p);
      else c.close();
    },
  });
  return new Response(body, { status: 200, headers: { ...headers, 'content-type': 'text/event-stream' } });
}

/** A fake TokenReview: `reviews` maps a token to the answer (`{ authenticated, audiences, username }`); an unknown token is unauthenticated. */
function fakeReview(reviews) {
  return (token) => {
    const r = reviews?.[token];
    if (r === 'throw') return Promise.reject(new Error('api server down'));
    return Promise.resolve(r ? { status: { authenticated: r.authenticated, audiences: r.audiences, user: { username: r.username } } } : { status: { authenticated: false } });
  };
}

const SERVICE = 'system:serviceaccount:pronto-factory:factory-controller';

/**
 * Runs `scenario` against the relay and the state API over one fresh ledger: `token` (the real credential the relay holds; absent means none),
 * `tokenThrows` (reading it throws, as a meter with no mounted Secret does — and a run that never asks for it must not notice),
 * `calls` (that many settled calls of the run already in the ledger, at nothing: what a call-count cap is admitted against),
 * `run` (a run registered directly: `{ runId, issue, key, upstream?, caps }`), `reviews` (token -> TokenReview answer) and `upstream`
 * (one spec, or a list used in order), then `steps` in order: `{ via: "relay" | "state", method, path, headers?, body? }` (`body` is
 * JSON-encoded unless it is a string). Returns what each answered (`status`, `text`, `json`), what the upstream received (`sent`: url,
 * authorization, anthropic-beta, whether an x-api-key came, the body text), whether the credential was read at all (`tokenRead`), the
 * ledger's `calls`, and the run rows. PRONTO-3671's local-run options: `reservations` (calls already in flight, `[{ maxTokens }]`),
 * `tokensSettled` (output tokens the run's settled calls already hold), `localCaps` (overrides of `relay.local.caps`, so a body limit
 * is tested with a small body) and, on a step, `abortAfter` (the client disconnects after the answer: whether the signal the relay gave
 * the upstream is aborted then comes back as `signalPassed` and `signalAborted`).
 */
export async function meterRun(scenario) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-meter-' });
  const db = open(`${dir}/ledger.sqlite`);
  try {
    if (scenario.run) registerRun(db, { runId: scenario.run.runId, issue: scenario.run.issue, keyHash: sha(scenario.run.key), ...(scenario.run.upstream ? { upstream: scenario.run.upstream } : {}), caps: scenario.run.caps }, NOW.toISOString());
    for (let i = 0; i < (scenario.calls ?? 0); i++) {
      db.prepare("INSERT INTO calls (run_id, issue, ts, model, path, status, usd_nano, source) VALUES (?, ?, ?, ?, '/v1/messages', 200, 0, 'usage')")
        .run(scenario.run.runId, scenario.run.issue, NOW.toISOString(), scenario.callsModel ?? null);
    }
    for (const r of scenario.reservations ?? []) reserve(db, { runId: scenario.run.runId, issue: scenario.run.issue }, 0, 'qwen4-local', '/v1/messages', NOW.toISOString(), r.maxTokens);
    if (scenario.tokensSettled) {
      db.prepare("INSERT INTO calls (run_id, issue, ts, model, path, status, usd_nano, source, output) VALUES (?, ?, ?, 'qwen4-local', '/v1/messages', 200, 0, 'usage', ?)")
        .run(scenario.run.runId, scenario.run.issue, NOW.toISOString(), scenario.tokensSettled);
    }
    const sent = [];
    const signals = [];
    const specs = Array.isArray(scenario.upstream) ? [...scenario.upstream] : null;
    const token = scenario.token ?? '';
    let tokenRead = 0;
    const relay = createRelay({
      db, now: () => NOW,
      rules: scenario.maxBodyBytes || scenario.localCaps
        ? { ...meter, relay: { ...meter.relay, ...(scenario.maxBodyBytes ? { maxBodyBytes: scenario.maxBodyBytes } : {}), local: { ...meter.relay.local, caps: { ...meter.relay.local.caps, ...(scenario.localCaps ?? {}) } } } }
        : meter,
      readToken: () => {
        tokenRead++;
        if (scenario.tokenThrows) throw new Error('ENOENT: the meter has no credential file');
        return token;
      },
      fetchUpstream: (url, init) => {
        signals.push(init.signal ?? null);
        const h = new Headers(init.headers);
        const body = init.body instanceof Uint8Array ? new TextDecoder().decode(init.body) : null;
        sent.push({ url, method: init.method, authorization: h.get('authorization'), beta: h.get('anthropic-beta'), apiKey: h.has('x-api-key'), host: h.get('host'), names: [...h.keys()].sort(), body });
        try {
          return Promise.resolve(upstreamAnswer(specs ? (specs.shift() ?? scenario.upstream[0]) : (scenario.upstream ?? { kind: 'throw' }), token));
        } catch (e) {
          return Promise.reject(e);
        }
      },
    });
    const state = createStateApi({ db, now: () => NOW, tokenReview: fakeReview(scenario.reviews) });
    const out = [];
    for (const step of scenario.steps) {
      const body = step.body === undefined ? undefined : typeof step.body === 'string' ? step.body : JSON.stringify(step.body);
      const client = new AbortController();
      const req = new Request(`http://meter.test${step.path}`, { method: step.method, headers: step.headers ?? {}, body, signal: client.signal });
      const res = await (step.via === 'state' ? state : relay)(req);
      const text = await res.text();
      let json = null;
      try {
        json = JSON.parse(text);
      } catch { /* not JSON */ }
      if (step.abortAfter) client.abort();
      out.push({ status: res.status, text, json, errorEvent: /^event: error$/m.test(text), headers: Object.fromEntries(res.headers), headerNames: [...res.headers.keys()].sort() });
    }
    const calls = db.prepare('SELECT run_id, status, usd_nano, source, error, output FROM calls ORDER BY id').all().map((c) => ({ ...c, usd: Number(c.usd_nano) / 1e9, usd_nano: undefined }));
    const reservations = Number(db.prepare('SELECT COUNT(*) AS n FROM reservations').get().n);
    const runs = db.prepare('SELECT run_id, upstream, stopped, stop_reason, removed IS NOT NULL AS removed FROM runs ORDER BY run_id').all().map((r) => ({ ...r }));
    const everything = JSON.stringify(out);
    const signalPassed = signals.map((x) => x instanceof AbortSignal);
    const signalAborted = signals.map((x) => x?.aborted === true);
    return { steps: out, sent, calls, reservations, runs, tokenRead, signalPassed, signalAborted, tokenEchoed: token !== '' && everything.includes(token), keyEchoed: scenario.run ? everything.includes(scenario.run.key) : false };
  } finally {
    db.close();
    Deno.removeSync(dir, { recursive: true });
  }
}

/** A TokenReview answer that admits the controller: handy for the cases. */
export const controllerReview = { authenticated: true, audiences: [meter.state.audience], username: SERVICE };

/** Restarts the ledger with a call in flight: the reservation is settled at worst case, once, and the run is charged for it. */
export async function orphanRestart() {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-meter-' });
  const { reserve, settleOrphans, figures } = await import('../../factory/ledger.ts');
  const db = open(`${dir}/ledger.sqlite`);
  try {
    registerRun(db, { runId: 'run-orphan-1', issue: 'PRONTO-1', keyHash: sha('k'), caps: { attempt: 1, issue: 1, week: 1 } }, NOW.toISOString());
    reserve(db, { runId: 'run-orphan-1', issue: 'PRONTO-1' }, 0.25, 'claude-opus-5-5', '/v1/messages', NOW.toISOString());
    const first = settleOrphans(db, NOW.toISOString());
    const second = settleOrphans(db, NOW.toISOString());
    const f = figures(db, { runId: 'run-orphan-1', issue: 'PRONTO-1' }, '2026-12-01T00:00:00Z');
    return { first, second, settled: f.settled.attempt, inflight: f.inflight.attempt };
  } finally {
    db.close();
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The manifests as a flat view the cases check: kinds and names, hostPath uses, who mounts the Claude Secret, the Deployment's shape, the policy's rules. */
export function meterManifestView(imageOverride = null) {
  const ms = meterManifests(meter, imageOverride);
  const dep = ms.find((m) => m.kind === 'Deployment');
  const c = dep.spec.template.spec.containers[0];
  const secretName = meter.deploy.claudeSecret.name;
  const mountsSecret = ms.filter((m) => JSON.stringify(m).includes(`"secretName":"${secretName}"`)).map((m) => `${m.kind}/${m.metadata.name}`);
  const svc = ms.find((m) => m.kind === 'Service');
  const pol = ms.find((m) => m.kind === 'NetworkPolicy');
  return {
    kinds: ms.map((m) => `${m.kind}/${m.metadata.name}`),
    namespaces: [...new Set(ms.filter((m) => m.metadata.namespace).map((m) => m.metadata.namespace))],
    hostPath: JSON.stringify(ms).includes('hostPath'),
    mountsSecret,
    claudeMounts: c.volumeMounts.filter((v) => v.name === 'claude'),
    replicas: dep.spec.replicas,
    strategy: dep.spec.strategy.type,
    pvc: dep.spec.template.spec.volumes.find((v) => v.name === 'state').persistentVolumeClaim.claimName,
    pvcDeclared: ms.some((m) => m.kind === 'PersistentVolumeClaim' && m.metadata.name === meter.deploy.stateVolume.claim),
    pod: dep.spec.template.spec.securityContext,
    container: c.securityContext,
    image: c.image,
    ports: c.ports,
    servicePorts: svc.spec.ports.map((p) => [p.port, p.targetPort]),
    policyRules: pol.spec.ingress,
    policyTypes: pol.spec.policyTypes,
    tokenFile: c.env.find((e) => e.name === 'METER_CLAUDE_TOKEN_FILE').value,
    mountPaths: c.volumeMounts.map((v) => v.mountPath),
  };
}

/** Whether the shipped image is still the placeholder. */
export const imagePending = () => meterImagePending();

/** The attempt table's moves, over every `from` -> `to` pair: `allowed` as `from>to` and `refused` as `from>to` with its status (409 for all). */
export function attemptMoves() {
  const states = ['open', 'running', 'publishing', 'closed', 'stopped', 'failed'];
  const all = states.flatMap((from) => states.map((to) => ({ pair: `${from}>${to}`, r: attemptMove(from, to) })));
  return { allowed: all.filter((x) => x.r.ok).map((x) => x.pair), refused: all.filter((x) => !x.r.ok).map((x) => x.pair), statuses: [...new Set(all.filter((x) => !x.r.ok).map((x) => x.r.status))] };
}

/** Two active attempts of one issue written straight into the ledger: the unique partial index refuses the second (its error text), a terminal one is not held to it. */
export function activeIndexRefuses() {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-index-' });
  const db = open(`${dir}/ledger.sqlite`);
  try {
    const put = db.prepare("INSERT INTO attempts (key, n, kind, started, cap_usd, state) VALUES (?, ?, 'implement', '2026-12-10T15:00:00Z', 1, ?)");
    put.run('PRONTO-1', 1, 'closed');
    put.run('PRONTO-1', 2, 'failed');
    put.run('PRONTO-2', 1, 'running');
    let error = null;
    try { put.run('PRONTO-2', 2, 'open'); } catch (e) { error = String(e.message); }
    let other = null;
    try { put.run('PRONTO-3', 1, 'open'); } catch (e) { other = String(e.message); }
    let mac = null;
    try { db.prepare("INSERT INTO attempts (key, n, kind, started, cap_usd) VALUES ('PRONTO-2', 3, 'implement', '2026-12-10T15:00:00Z', 1)").run(); } catch (e) { mac = String(e.message); }
    return { error, other, mac };
  } finally {
    db.close();
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The exit codes and the terminal state each means. */
export const exitStates = (codes) => Object.fromEntries(codes.map((c) => [c, exitState(c)]));

/** Whether a transcript of `bytes` named `name` may be stored beside `existing`: status and the pure rule's word. */
export const transcriptVerdict = (name, bytes, existing = {}, stored = 0) => {
  const r = transcriptAllowed(name, bytes, existing, meter, stored);
  return { ok: r.ok, status: r.ok ? 200 : r.status };
};

/** Whether every path gets a name of its own. */
export const transcriptDistinct = (rels) => new Set(rels.map((r) => transcriptNameOf(r))).size === rels.length;

/** The name a transcript file is stored under. */
export const transcriptName = (rel) => transcriptNameOf(rel);

/** A transcript folder's whole check: every file under it as `{ name, size }`, sorted. */
const filesUnder = (dir) => {
  const out = [];
  const walk = (d, prefix) => {
    let es = [];
    try { es = [...Deno.readDirSync(d)]; } catch { return; }
    for (const e of es) {
      if (e.isDirectory) walk(`${d}/${e.name}`, `${prefix}${e.name}/`);
      else out.push({ name: `${prefix}${e.name}`, size: Deno.statSync(`${d}/${e.name}`).size });
    }
  };
  walk(dir, '');
  return out.sort((a, b) => (a.name < b.name ? -1 : 1));
};

/**
 * Runs the attempt ledger through the state API over one fresh ledger and transcript folder. `steps` are `{ method, path, headers?, body?, bytes?, at? }`:
 * `body` is JSON, `bytes` a transcript of that many bytes (a letter each), `at` the clock for that step (ISO, default the base time); the caller is the controller unless
 * `headers` says otherwise. Returns each answer, the attempts table and the files under the transcript folder.
 */
export async function attemptsRun(scenario) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-attempts-' });
  let db = open(`${dir}/ledger.sqlite`);
  try {
    let clock = NOW;
    const rules = scenario.limits ? { ...meter, attempts: { ...meter.attempts, transcripts: { ...meter.attempts.transcripts, ...scenario.limits } } } : meter;
    const make = () => createStateApi({ db, now: () => clock, rules, tokenReview: fakeReview({ ctl: controllerReview, ...(scenario.reviews ?? {}) }), runsDir: `${dir}/runs` });
    let state = make();
    for (const a of scenario.seed ?? []) {
      db.prepare('INSERT INTO attempts (key, n, kind, started, ended, cap_usd, exit) VALUES (?, ?, ?, ?, ?, ?, ?)').run(a.key, a.n, a.kind ?? 'implement', NOW.toISOString(), NOW.toISOString(), 1, 0);
    }
    // a directory where a transcript is to be renamed to: the rename fails after the temporary file was written
    for (const b of scenario.blockNames ?? []) Deno.mkdirSync(`${dir}/runs/${b}`, { recursive: true });
    const out = [];
    for (const step of scenario.steps) {
      clock = step.at ? new Date(step.at) : NOW;
      if (step.restart) {
        // The meter pod restarted: its database is opened again from the volume, its transcripts are the files left.
        db.close();
        db = open(`${dir}/ledger.sqlite`);
        state = make();
        continue;
      }
      const body = step.bytes !== undefined ? new Uint8Array(step.bytes).fill(120) : step.body === undefined ? undefined : typeof step.body === 'string' ? step.body : JSON.stringify(step.body);
      const req = new Request(`http://meter.test${step.path}`, { method: step.method, headers: step.headers ?? { authorization: 'Bearer ctl' }, body });
      const res = await state(req);
      const text = await res.text();
      let json = null;
      try { json = JSON.parse(text); } catch { /* not JSON */ }
      out.push({ status: res.status, json, text: text.length > 200 ? `${text.slice(0, 200)}...` : text });
    }
    const attempts = db.prepare('SELECT key, n, kind, state, run_id, ended IS NOT NULL AS ended, exit, reason, session, pr FROM attempts ORDER BY key, n').all().map((r) => ({ ...r }));
    const runRows = db.prepare('SELECT run_id, stopped, stop_reason FROM runs ORDER BY run_id').all().map((r) => ({ ...r }));
    const index = db.prepare("SELECT sql FROM sqlite_master WHERE name = 'attempts_one_active'").get();
    return { steps: out, attempts, runs: runRows, files: filesUnder(`${dir}/runs`), index: index?.sql ?? null };
  } finally {
    db.close();
    Deno.removeSync(dir, { recursive: true });
  }
}

/**
 * The controller's StateClient against the state API itself (no network): `ops` run in order on one client or on a named one (`as`): `open` (issue, runId, capUsd),
 * `move` (to, fields), `close` (exit, reason), `put` (rel, bytes) and `get` (name), each answered as `{ op, ... }`. `down` makes every call throw (a meter that cannot be reached).
 */
export async function stateClientRun(scenario) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-client-' });
  const db = open(`${dir}/ledger.sqlite`);
  try {
    const state = createStateApi({ db, now: () => NOW, tokenReview: fakeReview({ ctl: controllerReview }), runsDir: `${dir}/runs` });
    const call = (method, path, body) => {
      if (scenario.down) return Promise.reject(new Error('connection refused'));
      if (path.endsWith('/transition') && !(body instanceof Uint8Array) && (scenario.failMoves ?? []).includes(body?.to)) return Promise.reject(new Error('connection reset'));
      const raw = body instanceof Uint8Array;
      return state(new Request(`http://meter.test${path}`, { method, headers: { authorization: 'Bearer ctl' }, body: body === undefined ? undefined : raw ? body : JSON.stringify(body) }))
        .then(async (r) => {
          const bytes = new Uint8Array(await r.arrayBuffer());
          let json = null;
          try { json = JSON.parse(new TextDecoder().decode(bytes)); } catch { /* not JSON */ }
          return { status: r.status, json, bytes };
        });
    };
    const logs = [];
    const lost = [];
    const clients = {};
    const out = [];
    for (const op of scenario.ops) {
      const c = clients[op.as ?? 'a'] ??= new StateClient(call, { retries: 0, retryMs: 1, log: (l) => logs.push(l), onLost: (w) => lost.push(w) });
      if (op.op === 'open') out.push({ op: 'open', ...(await c.open({ issue: op.issue, kind: op.kind ?? 'implement', runId: op.runId, capUsd: op.capUsd ?? 1 })) });
      else if (op.op === 'move') out.push({ op: 'move', ...(await c.move(op.to, op.fields ?? {})) });
      else if (op.op === 'close') out.push({ op: 'close', ...(await c.close(op.exit, op.reason ?? null, op.fields ?? {})) });
      else if (op.op === 'put') out.push({ op: 'put', ok: await c.putTranscript(op.rel, new Uint8Array(op.bytes).fill(121)) });
      else if (op.op === 'external') out.push({ op: 'external', status: (await call(op.method, op.path, op.body)).status });
      else if (op.op === 'beat') {
        c.startHeartbeat(5);
        await new Promise((res) => setTimeout(res, 80));
        c.stopHeartbeat();
        out.push({ op: 'beat', lost: lost.length });
      } else if (op.op === 'get') out.push({ op: 'get', size: (await c.getTranscript(op.name))?.length ?? null });
      out.push({ op: 'state', state: c.state, held: c.held });
    }
    const attempts = db.prepare('SELECT key, n, state, exit, reason, run_id FROM attempts ORDER BY key, n').all().map((r) => ({ ...r }));
    return { ops: out, attempts, logs, lost, files: filesUnder(`${dir}/runs`).map((f) => f.name) };
  } finally {
    db.close();
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The retention sweep on a ledger and a runs folder: `attempts` (`{ runId, state, endedAt }`), `files` (`{ run, name, bytes, ageS? }`) and `now`; returns the folders left, the run ids swept and the files left. */
export function sweepRun(scenario) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-sweep-' });
  const db = open(`${dir}/ledger.sqlite`);
  try {
    let n = 0;
    for (const a of scenario.attempts) {
      n++;
      db.prepare('INSERT INTO attempts (key, n, kind, started, ended, cap_usd, state, run_id) VALUES (?, ?, ?, ?, ?, 1, ?, ?)').run(`PRONTO-${n}`, 1, 'implement', a.endedAt ?? NOW.toISOString(), a.state === 'running' ? null : (a.endedAt ?? NOW.toISOString()), a.state, a.runId);
    }
    for (const f of scenario.files) {
      Deno.mkdirSync(`${dir}/runs/${f.run}`, { recursive: true });
      const path = `${dir}/runs/${f.run}/${f.name}`;
      Deno.writeFileSync(path, new Uint8Array(f.bytes ?? 1));
      if (f.ageS) Deno.utimeSync(path, new Date(NOW.getTime() - f.ageS * 1000), new Date(NOW.getTime() - f.ageS * 1000));
    }
    const gone = sweepTranscripts(db, `${dir}/runs`, NOW);
    return { gone: gone.sort(), left: filesUnder(`${dir}/runs`).map((f) => f.name) };
  } finally {
    db.close();
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Which of `finished` (`{ runId, ended }`) the retention rule deletes at the base time. */
export const retentionDeletes = (finished) => transcriptsToDelete(finished, NOW.toISOString()).sort();
