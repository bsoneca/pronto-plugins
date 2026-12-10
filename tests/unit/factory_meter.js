// What the meter service's cases call (tests/unit/factory_meter_service.cue, namespace `factoryrun`): the relay and the state API run over a
// temporary SQLite ledger, with a fake upstream and a fake TokenReview. Every token, key and amount is an invented placeholder.
import { createHash } from 'node:crypto';
import { meter } from '../../factory/meter.js';
import { meterImagePending, meterManifests } from '../../factory/substrate.js';
import { open, registerRun } from '../../factory/ledger.ts';
import { createRelay, createStateApi } from '../../factory/meter.ts';

const enc = new TextEncoder();
const sha = (s) => createHash('sha256').update(s).digest('hex');
const NOW = new Date('2026-12-10T15:00:00Z');

/** An upstream answer from its spec: `json` (a body), `sse` (events, sent in chunks of `chunk` characters), `error` (a status and a body) or `throw`. */
function upstreamAnswer(spec, token) {
  const headers = { 'anthropic-ratelimit-unified-5h-utilization': '0.42', 'anthropic-ratelimit-unified-status': 'allowed', 'x-other': 'dropped', 'anthropic-organization-id': 'org-secret', 'request-id': 'req_1' };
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
 * `run` (a run registered directly: `{ runId, issue, key, caps }`), `reviews` (token -> TokenReview answer) and `upstream` (one spec, or a list used in order),
 * then `steps` in order: `{ via: "relay" | "state", method, path, headers?, body? }` (`body` is JSON-encoded unless it is a string). Returns what each answered
 * (`status`, `text`, `json`), what the upstream received (`sent`: url, authorization, anthropic-beta, whether an x-api-key came, the body text), the ledger's
 * `calls`, and the run rows.
 */
export async function meterRun(scenario) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-meter-' });
  const db = open(`${dir}/ledger.sqlite`);
  try {
    if (scenario.run) registerRun(db, { runId: scenario.run.runId, issue: scenario.run.issue, keyHash: sha(scenario.run.key), caps: scenario.run.caps }, NOW.toISOString());
    const sent = [];
    const specs = Array.isArray(scenario.upstream) ? [...scenario.upstream] : null;
    const token = scenario.token ?? '';
    const relay = createRelay({
      db, now: () => NOW, rules: scenario.maxBodyBytes ? { ...meter, relay: { ...meter.relay, maxBodyBytes: scenario.maxBodyBytes } } : meter,
      readToken: () => token,
      fetchUpstream: (url, init) => {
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
      const req = new Request(`http://meter.test${step.path}`, { method: step.method, headers: step.headers ?? {}, body });
      const res = await (step.via === 'state' ? state : relay)(req);
      const text = await res.text();
      let json = null;
      try {
        json = JSON.parse(text);
      } catch { /* not JSON */ }
      out.push({ status: res.status, text, json, errorEvent: /^event: error$/m.test(text), headers: Object.fromEntries(res.headers), headerNames: [...res.headers.keys()].sort() });
    }
    const calls = db.prepare('SELECT run_id, status, usd_nano, source, error FROM calls ORDER BY id').all().map((c) => ({ ...c, usd: Number(c.usd_nano) / 1e9, usd_nano: undefined }));
    const reservations = Number(db.prepare('SELECT COUNT(*) AS n FROM reservations').get().n);
    const runs = db.prepare('SELECT run_id, stopped, stop_reason, removed IS NOT NULL AS removed FROM runs ORDER BY run_id').all().map((r) => ({ ...r }));
    const everything = JSON.stringify(out);
    return { steps: out, sent, calls, reservations, runs, tokenEchoed: token !== '' && everything.includes(token), keyEchoed: scenario.run ? everything.includes(scenario.run.key) : false };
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
