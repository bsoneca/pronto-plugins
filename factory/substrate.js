// Pure multi-node Agent Substrate (ate.dev) planning, manifest generation,
// isolation verification, and workflow evaluation logic (zero I/O).
import configJson from "./config.json" with { type: "json" };
import substrateJson from "./substrate.json" with { type: "json" };
import { meter as meterRules, validateRegistration } from "./meter.js";
import { breakerOpen, tripsBreaker } from "../devflow/flow.js";
import { validateTranscriptEntry } from "./run.js";

export const config = configJson;
export const substrate = substrateJson;

/** The label that names a worker's role: a WorkerPool carries it and its roles' ActorTemplates select on it (never a node name). */
export const ROLE_LABEL = "pronto.dev/factory-role";

const DIGEST_RE = /^([a-z0-9.-]+(:[0-9]+)?\/)?[a-z0-9._/-]+(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}$/;
const TOKEN_RE = /sk-ant-(?:oat|api)\d*-[A-Za-z0-9_-]{8,}/;
const HOST_RE = /^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$/;
const GITHUB_RE = /(^|\.)github(?:usercontent)?\.com$/i;
const IPV4_RE = /^\d{1,3}(?:\.\d{1,3}){3}$/;

function assertNoReservedAteLabels(labels, context) {
  for (const k of Object.keys(labels ?? {})) {
    if (k.startsWith("ate.dev/") || k.includes(".ate.dev/")) {
      throw new Error(`${context}: reserved label key ${k} (ate.dev domain is reserved)`);
    }
  }
}

/** Generates the 3-node kind.x-k8s.io/v1alpha4 cluster YAML from substrate config. */
export function kindClusterConfigYaml(substrateCfg = substrate) {
  const k = substrateCfg.kind;
  const fgLines = Object.entries(k.featureGates ?? {})
    .map(([name, val]) => `  ${name}: ${Boolean(val)}`);
  const rcLines = Object.entries(k.runtimeConfig ?? {})
    .map(([name, val]) => `  ${JSON.stringify(name)}: ${JSON.stringify(String(val))}`);
  const nodeLines = (k.nodes ?? []).map((role) => `  - role: ${role}`);
  return [
    `kind: ${k.kind}`,
    `apiVersion: ${k.apiVersion}`,
    "featureGates:",
    ...fgLines,
    "runtimeConfig:",
    ...rcLines,
    "networking:",
    `  ipFamily: ${k.ipFamily}`,
    "kubeadmConfigPatches:",
    "  - |",
    "    kind: KubeletConfiguration",
    "    apiVersion: kubelet.config.k8s.io/v1beta1",
    `    serializeImagePulls: ${Boolean(k.serializeImagePulls)}`,
    `    maxParallelImagePulls: ${Number(k.maxParallelImagePulls)}`,
    "nodes:",
    ...nodeLines,
    "",
  ].join("\n");
}

/** Generates a CRD-compliant ate.dev/v1 WorkerPool manifest.
 * @param {any} poolCfg
 * @param {string | null} [workerImageOverride]
 */
export function workerPoolManifest(poolCfg, workerImageOverride = null) {
  if (!poolCfg || typeof poolCfg !== "object") {
    throw new Error("poolCfg is required");
  }
  const workerImage = String(workerImageOverride ?? poolCfg.workerImage ?? substrate.workerImage).trim();
  if (!workerImage) {
    throw new Error(`workerPool ${poolCfg.name}: spec.workerImage is required`);
  }
  if (!DIGEST_RE.test(workerImage)) {
    throw new Error(`workerPool ${poolCfg.name}: workerImage must be pinned by @sha256 digest: ${workerImage}`);
  }
  assertRegistryRef(workerImage, substrate.registry, `workerPool ${poolCfg.name}`);
  const labels = { ...(poolCfg.labels ?? {}) };
  assertNoReservedAteLabels(labels, `workerPool ${poolCfg.name}`);
  if (labels[ROLE_LABEL] !== poolCfg.role) {
    throw new Error(`workerPool ${poolCfg.name}: label ${ROLE_LABEL} must be the pool's role ${String(poolCfg.role)}`);
  }
  return {
    apiVersion: "ate.dev/v1",
    kind: "WorkerPool",
    metadata: {
      name: poolCfg.name,
      namespace: poolCfg.namespace,
      labels,
    },
    spec: {
      replicas: poolCfg.replicas,
      sandboxClasses: [{ name: poolCfg.sandboxClass }],
      workerImage,
      template: {
        labels: { ...labels },
        nodeSelector: {
          "kubernetes.io/hostname": poolCfg.nodeName,
        },
        resources: {
          requests: {
            cpu: poolCfg.requestsCpu,
            memory: poolCfg.requestsMemory,
          },
          limits: {
            cpu: poolCfg.limitsCpu,
            memory: poolCfg.limitsMemory,
          },
        },
      },
    },
  };
}

/** The worker pool of a role (the one whose role is it), or null.
 * @param {string} role @param {any} [substrateCfg] */
export function poolOfRole(role, substrateCfg = substrate) {
  return Object.values(substrateCfg.workerPools ?? {}).find((p) => /** @type {any} */ (p).role === role) ?? null;
}

/** A run's ActorTemplate name for a role: `<prefix>-<runId>-<role>`. Run ids are UUIDs and never reused, so a name never is (atenet caches policies for 10 s).
 * @param {string} runId @param {string} role @param {any} [substrateCfg] */
export function actorTemplateName(runId, role, substrateCfg = substrate) {
  assertRunId(runId);
  if (!substrateCfg.actors?.[role]) throw new Error(`actor template: unknown role ${String(role)}`);
  return `${substrateCfg.actorTemplates.prefix}-${runId}-${role}`;
}

/** The run id and role a per-run template name carries, or null for any other name.
 * @param {string} name @param {any} [substrateCfg] */
export function parseActorTemplateName(name, substrateCfg = substrate) {
  const lead = `${substrateCfg.actorTemplates.prefix}-`;
  const text = String(name);
  if (!text.startsWith(lead)) return null;
  for (const role of Object.keys(substrateCfg.actors ?? {})) {
    const tail = `-${role}`;
    if (!text.endsWith(tail)) continue;
    const runId = text.slice(lead.length, text.length - tail.length);
    if (new RegExp(meterRules.state.registration.runId).test(runId)) return { runId, role };
  }
  return null;
}

/** Generates a run's protojson-compliant ActorTemplate for a role, with headroom, trustBundle, and golden snapshot checks. It selects the role's pool by
 * that pool's labels (the role label), so it never names a node.
 * `extraEnv` (PRONTO-3671) are the env a local implement run adds to the template (`implementModel.local.<model>.env`), layered
 * over the role's own; the same refusals apply to them, so a local model's env can never name the Mac the actors may not reach.
 * @param {string} runId
 * @param {string} role "implement" | "verify"
 * @param {any} [substrateCfg]
 * @param {string | null} [imageOverride]
 * @param {{ name: string, value: string }[]} [extraEnv]
 */
export function actorTemplateManifest(runId, role, substrateCfg = substrate, imageOverride = null, extraEnv = null) {
  const templateName = actorTemplateName(runId, role, substrateCfg);
  const actorCfg = substrateCfg.actors[role];
  const image = String(imageOverride ?? substrateCfg.actorImage ?? "").trim();
  if (!DIGEST_RE.test(image)) {
    throw new Error(`actorTemplate ${templateName}: container image must be pinned by @sha256 digest: ${image}`);
  }
  assertRegistryRef(image, substrateCfg.registry, `actorTemplate ${templateName}`);
  const defaults = substrateCfg.actorDefaults;
  if (defaults.goldenSnapshotMode !== "GOLDEN_SNAPSHOT_MODE_DISABLED") {
    throw new Error(`actorTemplate ${templateName}: goldenSnapshotConfig.mode must be GOLDEN_SNAPSHOT_MODE_DISABLED`);
  }
  const tb = substrateCfg.trustBundle;
  if (!tb || !Array.isArray(tb.names) || !tb.names.includes("egress-mitm.ate.dev")) {
    throw new Error(`actorTemplate ${templateName}: trustBundle must include egress-mitm.ate.dev`);
  }
  const resolvedPool = poolOfRole(role, substrateCfg);
  if (!resolvedPool) {
    throw new Error(`actorTemplate ${templateName}: no worker pool for role ${role}`);
  }
  const poolLimitMiB = resolvedPool.poolMemoryLimitsMiB;
  const maxActorMemBytes = (poolLimitMiB - 64) * 1024 * 1024;
  if (defaults.actorMemoryBytes > maxActorMemBytes) {
    throw new Error(
      `actorTemplate ${templateName}: memoryBytes ${defaults.actorMemoryBytes} exceeds headroom ceiling ${maxActorMemBytes}`,
    );
  }
  const direct = substrateCfg.isolation?.directHost;
  // The local model server on the Mac (PRONTO-3671): the meter alone reaches it, so no actor's env names its address or its port.
  const gateway = substrateCfg.isolation?.hostGateway ?? null;
  const localPort = `:${meterRules.relay?.local?.port ?? ""}`;
  const env = [...(defaults.env ?? []), ...(actorCfg.env ?? []), ...(extraEnv ?? [])].map((e) => {
    const val = String(e.value ?? "");
    if (direct && val.includes(direct)) {
      throw new Error(`actorTemplate ${templateName}: env ${e.name} names the model API ${direct}: actors reach Claude only through the meter`);
    }
    if (gateway && val.includes(gateway)) {
      throw new Error(`actorTemplate ${templateName}: env ${e.name} names the local model server ${gateway}: the meter reaches it, never an actor`);
    }
    if (localPort !== ":" && val.includes(localPort)) {
      throw new Error(`actorTemplate ${templateName}: env ${e.name} names port ${localPort.slice(1)}, the local model server's: actors reach Claude only through the meter`);
    }
    if (TOKEN_RE.test(val)) {
      throw new Error(`actorTemplate ${templateName}: refused real Anthropic token in env ${e.name}`);
    }
    if (e.name === "CLAUDE_CODE_OAUTH_TOKEN" && val !== defaults.placeholderToken) {
      throw new Error(`actorTemplate ${templateName}: CLAUDE_CODE_OAUTH_TOKEN must be placeholder-do-not-use`);
    }
    return { name: e.name, value: val };
  });
  return {
    metadata: {
      atespace: substrateCfg.atespace,
      name: templateName,
    },
    workerSelector: {
      matchLabels: { ...(resolvedPool.labels ?? {}) },
    },
    snapshotConfig: {
      preferredFidelity: defaults.preferredFidelity,
      goldenSnapshotConfig: {
        mode: defaults.goldenSnapshotMode,
      },
    },
    resources: {
      limits: {
        cpuMillicores: defaults.cpuMillicores,
        memoryBytes: defaults.actorMemoryBytes,
      },
    },
    volumes: [
      {
        name: tb.volumeName,
        systemInfo: {
          dataSources: [
            {
              trustBundle: {
                names: [...tb.names],
                path: tb.path,
              },
            },
          ],
        },
      },
    ],
    containers: [
      {
        name: defaults.containerName,
        image,
        env,
        volumeMounts: [
          {
            name: tb.volumeName,
            mountPath: tb.mountPath,
          },
        ],
        wakeupProbe: {
          httpGet: {
            path: defaults.wakeupPath,
            port: defaults.port,
          },
          timeoutSeconds: defaults.wakeupTimeoutSeconds,
        },
      },
    ],
  };
}

function assertRunId(runId) {
  if (typeof runId !== "string" || !new RegExp(meterRules.state.registration.runId).test(runId)) throw new Error(`invalid run id: ${String(runId)}`);
}

/** The name of a run's key Secret in the run-key namespace: `<secretPrefix>-<runId>`.
 * @param {string} runId
 * @param {any} [cfg] substrate.runKeys */
export function runKeySecretName(runId, cfg = substrate.runKeys) {
  assertRunId(runId);
  return `${cfg.secretPrefix}-${runId}`;
}

/** The `ate-secret://` URI atenet-egress reads a run's key from (the run-key namespace only: the credential provider's policy allows no other).
 * @param {string} runId
 * @param {any} [cfg] */
export function runKeyUri(runId, cfg = substrate.runKeys) {
  return `ate-secret://k8s.io/default/${cfg.namespace}/${runKeySecretName(runId, cfg)}/${cfg.key}`;
}

/** `kubectl` arguments that create a run's key Secret from stdin (create, not apply: a second run with the same id is refused, and no
 * `last-applied-configuration` annotation copies the key); the key is never on argv.
 * @param {string} runId
 * @param {any} [cfg] */
export function runKeySecretCreateArgs(runId, cfg = substrate.runKeys) {
  return ["create", "secret", "generic", runKeySecretName(runId, cfg), "-n", cfg.namespace, `--from-file=${cfg.key}=/dev/stdin`];
}

/** @param {string} runId @param {any} [cfg] */
export function runKeySecretDeleteArgs(runId, cfg = substrate.runKeys) {
  return ["delete", "secret", runKeySecretName(runId, cfg), "-n", cfg.namespace, "--ignore-not-found"];
}

/** @param {string} runId @param {any} [cfg] */
export function runKeySecretGetArgs(runId, cfg = substrate.runKeys) {
  return ["get", "secret", runKeySecretName(runId, cfg), "-n", cfg.namespace, "--ignore-not-found", "-o", "name"];
}

/** A run key from random bytes (`runKeys.keyBytes` or more, from the config): its `keyPrefix` and their hex, within the meter's registration pattern.
 * @param {Uint8Array} bytes
 * @param {any} [cfg] substrate.runKeys */
export function newRunKey(bytes, cfg = substrate.runKeys) {
  if (!bytes || bytes.length < cfg.keyBytes) throw new Error(`a run key needs at least ${cfg.keyBytes} random bytes`);
  const key = `${cfg.keyPrefix}${[...bytes].map((b) => b.toString(16).padStart(2, "0")).join("")}`;
  if (!new RegExp(meterRules.state.registration.key).test(key)) throw new Error("run key does not match the meter's registration pattern");
  return key;
}

/** The part of a run's id that names its actors (`fa-<issue>-<short>`), which the sweep matches Secrets against.
 * @param {string} runId */
export function runShortId(runId) {
  assertRunId(runId);
  return runId.slice(0, 8);
}

/** The run ids of the active attempts (open, running or publishing) in the meter's `GET /v1/attempts` answer: the runs that are live, whatever their actors are
 * doing at the moment (a run has none between its two actors). Anything it cannot read is an error, never "no runs live".
 * @param {any} json */
export function activeRunIdsOf(json) {
  if (!json || !Array.isArray(json.attempts)) throw new Error("the meter's attempt list has an unknown shape");
  return json.attempts.filter((a) => a?.active === true && typeof a.runId === "string").map((a) => a.runId);
}

/** The run ids whose key Secret is stale: older than the sweep's grace, and with no active attempt at the meter (`activeRunIds`, from `activeRunIdsOf`).
 * @param {{ name: string, createdAt: string }[]} secrets the run-key namespace's Secrets
 * @param {string[]} activeRunIds the runs the meter holds an active attempt for
 * @param {number} nowMs
 * @param {any} [cfg] substrate (runKeys, controller) */
export function staleRunKeys(secrets, activeRunIds, nowMs, cfg = substrate) {
  const prefix = `${cfg.runKeys.secretPrefix}-`;
  const out = [];
  for (const sec of secrets ?? []) {
    if (typeof sec?.name !== "string" || !sec.name.startsWith(prefix)) continue;
    const runId = sec.name.slice(prefix.length);
    if (!new RegExp(meterRules.state.registration.runId).test(runId)) continue;
    const created = Date.parse(sec.createdAt);
    if (!Number.isFinite(created) || nowMs - created < cfg.controller.sweepGraceMs) continue;
    if ((activeRunIds ?? []).includes(runId)) continue;
    out.push(runId);
  }
  return out;
}

/** What a meter poll means for a run: the consecutive failures so far and, once they pass `controller.pollFailLimit`, a stop (fail closed:
 * a run the controller can no longer see is a run it cannot cap); a meter-reported stop wins. `status` is the state API's answer or null.
 * @param {number} failures the failed polls in a row before this one
 * @param {any} status
 * @param {any} [cfg] substrate.controller */
export function meterPoll(failures, status, cfg = substrate.controller) {
  if (status) {
    return { failures: 0, stop: meterStopReason(status) };
  }
  const n = failures + 1;
  return { failures: n, stop: n >= cfg.pollFailLimit ? `stopped by the controller: the meter did not answer ${n} polls in a row` : null };
}

/** How a run ends once the meter has a say: a stop (`meterStop`, a reason or null) turns a run that failed, or was aborted by the watcher,
 * into exit 5 with the stop's reason; a run that finished clean (exit 0, not aborted) stays finished.
 * @param {{ exit: number, reason: string | null, meterStop: string | null, aborted?: boolean }} run */
export function exitWithMeter({ exit, reason, meterStop, aborted = false }) {
  if (meterStop !== null && meterStop !== undefined && (exit !== 0 || aborted)) return { exit: 5, reason: meterStop };
  return { exit, reason };
}

/** The blocked-target probes, from the config: what the actor's script loops over.
 * @param {any} [isolationCfg] */
export function blockedProbeSpecs(isolationCfg = substrate.isolation) {
  return (isolationCfg.blockedTargets ?? []).map((t) => ({ name: t.name, host: t.host, port: t.port, probe: t.probe }));
}

/** The caps a run is registered with: the attempt's effective cap (the CLI cap, the attempt cap and what the issue and week have left in the
 * controller's ledger), and the issue and week totals, which the meter counts over its own calls only (so nothing is counted twice).
 * @param {number} attemptCap
 * @param {{ issue: number, week: number }} caps */
export function meterCaps(attemptCap, caps) {
  return { attempt: Math.round(attemptCap * 1e6) / 1e6, issue: caps.issue, week: caps.week };
}

/** The body of `POST /v1/runs`, checked by the meter's own rule before it is sent. `upstream` binds the run to the model API its
 * calls go to (PRONTO-3671): `"local"` for an implement run on the Mac's local model, and the meter's default (`"anthropic"`)
 * when the run does not say.
 * @param {{ runId: string, issue: string, key: string, upstream?: string, caps: { attempt: number, issue: number, week: number } }} run */
export function meterRegistration(run) {
  const body = { runId: run.runId, issue: run.issue, key: run.key, caps: run.caps };
  if (run.upstream !== undefined && run.upstream !== null) body.upstream = run.upstream;
  const v = validateRegistration(body);
  if (!v.ok) throw new Error(`meter registration refused: ${v.error?.error?.message ?? "invalid"}`);
  return body;
}

/** Why the meter stopped a run (its `GET /v1/runs/<id>` answer), or null while it runs.
 * @param {any} status */
export function meterStopReason(status) {
  if (!status || status.stopped !== true) return null;
  return `stopped by the meter: ${String(status.stopReason ?? "stopped")}`;
}

/** What a run reports of its meter figures: the state, settled and in-flight spend per scope, and the call count.
 * @param {any} status */
export function meterFigures(status) {
  return {
    stopped: status?.stopped === true,
    stopReason: status?.stopReason ?? null,
    settled: status?.settled ?? null,
    inflight: status?.inflight ?? null,
    calls: typeof status?.calls === "number" ? status.calls : null,
  };
}

/** What a run reports of its cost when its own path gave it no figure (PRONTO-3764): the meter's settled spend for the attempt — every call
 * through the run's key, whoever made it — or the figure the run already has. `null` only when neither says. A run that died mid-Claude would
 * otherwise record no spend at all, however much it had spent.
 * @param {number | null} costUsd
 * @param {any} status the meter's `GET /v1/runs/<id>` answer, or null
 */
export function meterCostUsd(costUsd, status) {
  if (typeof costUsd === "number" && Number.isFinite(costUsd)) return costUsd;
  const attempt = meterFigures(status).settled?.attempt;
  return typeof attempt === "number" && Number.isFinite(attempt) ? attempt : null;
}

/** What a failed poll of an actor's command means (PRONTO-3764): `retry` (wait `waitMs` and poll the same job again) or `diagnose` (the failure
 * is not transient, or the retries are spent, so the caller reads the actor's own state — `actorGoneVerdict` — and closes the attempt with what
 * it says). Transient: a 502, 503 or 504 from atenet-router or the actor's proxy, a fetch `TypeError` (the connection never came up) and the
 * per-poll timeout of the transfer's own 15 s deadline (Deno rejects `AbortSignal.timeout` with a `TimeoutError`, a fetch aborted by a signal with an
 * `AbortError`: both are the poll not landing, never the run's phase abort, which is checked first by the caller and is named `PhaseAbort`). Not transient: a 404 (the job is gone, so no poll will ever answer it) and the run's
 * own phase abort, whose error is named `PhaseAbort` — an eviction, a deadline or a signal ends the run, it is never polled again.
 * The backoff is 2/4/8/16/32 s over `actorPoll.maxConsecutive` failures, and never past `actorPoll.maxWaitS` since the last good poll.
 * @param {{ status?: number | null, errName?: string | null, consecutive?: number, sinceOkMs?: number }} p
 * @param {{ maxConsecutive: number, maxWaitS: number }} [cfg] substrate.actorPoll
 * @returns {{ action: "retry" | "diagnose", waitMs: number }} */
export function pollErrorVerdict({ status = null, errName = null, consecutive = 0, sinceOkMs = 0 }, cfg = substrate.actorPoll) {
  const n = Math.max(0, Number(consecutive) || 0);
  const leftMs = cfg.maxWaitS * 1000 - Math.max(0, Number(sinceOkMs) || 0);
  const transient = status === 502 || status === 503 || status === 504 || errName === "TypeError" || errName === "AbortError" || errName === "TimeoutError";
  if (!transient || n >= cfg.maxConsecutive || leftMs <= 0) return { action: "diagnose", waitMs: 0 };
  return { action: "retry", waitMs: Math.min(2000 * 2 ** n, leftMs) };
}

/** What the actor's worker pod says (PRONTO-3764): the pods of the actor's worker pool in the controller's namespace (`kubectl get pods -n
 * pronto-factory -o json`), narrowed to the ones the actor ran on — the pool the actor reports (`status.workerAssignment.workerPool`: a pod is
 * `<pool>-...` or carries the pool's name in a label) and its node (`status.assignedNode`) when both are known — and their container
 * statuses merged as one `podJson` for `actorGoneVerdict`. null when no pod matches.
 * @param {any} podsJson `kubectl get pods -o json` (a `{items: [...]}` list)
 * @param {any} actorJson
 * @returns {{ status: { containerStatuses: any[] } } | null} */
export function workerPodJson(podsJson, actorJson) {
  const pool = actorJson?.status?.workerAssignment?.workerPool;
  if (typeof pool !== "string" || pool === "") return null;
  const node = actorJson?.status?.assignedNode ?? actorJson?.status?.workerAssignment?.nodeName;
  const items = Array.isArray(podsJson?.items) ? podsJson.items : Array.isArray(podsJson) ? podsJson : [];
  const mine = items.filter((p) => {
    const name = String(p?.metadata?.name ?? "");
    const inPool = name === pool || name.startsWith(`${pool}-`) || Object.values(p?.metadata?.labels ?? {}).includes(pool);
    return inPool && (typeof node !== "string" || node === "" || p?.spec?.nodeName === undefined || p.spec.nodeName === node);
  });
  if (mine.length === 0) return null;
  return { status: { containerStatuses: mine.flatMap((p) => (Array.isArray(p?.status?.containerStatuses) ? p.status.containerStatuses : [])) } };
}

/** The actor states `actorGoneVerdict` reads as an end: only the ones that explicitly say so. Any other state (running, suspended, pending,
 * resuming, suspending, creating, ...) is a live actor, and says nothing about a failed poll. */
const ACTOR_TERMINAL_STATE = /^(ACTOR_STATE_)?(FAILED|ERROR|TERMINATED|TERMINATING|DELETED|DELETING|EXITED|STOPPED|KILLED|COMPLETED|SUCCEEDED|GONE|OOM_?KILLED)$/i;

/** A memory figure in GiB, one decimal. @param {number} bytes */
const gibOne = (bytes) => String(Math.round((bytes / 1073741824) * 10) / 10);

/** What an actor's end means to the run whose poll of its command failed (PRONTO-3764): `{exit, reason}` when the actor's own state or its
 * worker pod's says how it ended, and `{exit: null, reason: null}` while it is alive or says nothing legible — then the caller closes the
 * attempt with the poll's own error, not with a guess. Modelled on controller.js `jobOutcome`'s mapping of the controller Job's own pod:
 * `OOMKilled`, or the 137 a cgroup out-of-memory kill leaves the shell, is `actorExits.oomKilled` with a reason naming the actor's memory
 * limit; any other end is `actorExits.gone` and says the cause is unknown (never a guess of one), with the last memory the run read when it
 * has one (`lastMemory`, the last snapshot's `{current, peak}` in bytes). `podJson` is the worker pod the actor ran on (`workerPodJson`), read
 * only for its `containerStatuses[]`' `terminated` and `lastState.terminated`. Only a state that says the actor ended (`ACTOR_TERMINAL_STATE`)
 * is an end: every other state is live.
 * @param {any} actorJson the actor as `ate get actors -a <atespace> -o json` lists it, or null when it is not there
 * @param {any} [podJson]
 * @param {any} [cfg] substrate
 * @param {{ current?: number | null, peak?: number | null } | null} [lastMemory]
 * @returns {{ exit: number | null, reason: string | null }} */
export function actorGoneVerdict(actorJson, podJson = null, cfg = substrate, lastMemory = null) {
  const x = cfg.actorExits;
  const limit = cfg.actorDefaults.actorMemoryBytes;
  const giB = Math.round((limit / 1073741824) * 10) / 10;
  const seen = [lastMemory?.peak, lastMemory?.current].filter((n) => typeof n === "number" && Number.isFinite(n) && n > 0);
  const mem = seen.length > 0 ? `; last memory ${gibOne(Math.max(...seen))}/${giB} GiB` : "";
  if (!actorJson) return { exit: x.gone, reason: `actor ended (cause unknown; not listed${mem})` };
  const ends = [actorJson?.status?.terminated, actorJson?.status?.lastState?.terminated]
    .concat((podJson?.status?.containerStatuses ?? []).flatMap((s) => [s?.state?.terminated, s?.lastState?.terminated]))
    .filter((t) => t && typeof t === "object");
  if (ends.some((t) => t.reason === "OOMKilled" || Number(t.exitCode) === 137)) {
    return { exit: x.oomKilled, reason: `actor out of memory (${giB} GiB)` };
  }
  const code = ends.map((t) => Number(t.exitCode)).find((c) => Number.isInteger(c) && c > 0);
  if (code !== undefined) return { exit: x.gone, reason: `actor ended (cause unknown; exit ${code}${mem})` };
  const state = String(actorJson?.status?.state ?? actorJson?.status?.phase ?? actorJson?.status?.reason ?? "unknown");
  if (!ACTOR_TERMINAL_STATE.test(state)) return { exit: null, reason: null };
  return { exit: x.gone, reason: `actor ended (cause unknown; state ${state.replace(/[^A-Za-z0-9_.-]/g, "?").slice(0, 40)}${mem})` };
}

/** A tool name an actor's transcript carries, as the controller may log it (PRONTO-3764): the actor is untrusted, so only a plain name
 * (letters, digits and `_ . : -`, 1 to 64 of them) passes, and anything else is `?`.
 * @param {unknown} name */
export function safeToolName(name) {
  return typeof name === "string" && /^[A-Za-z0-9_.:-]{1,64}$/.test(name) ? name : "?";
}

/** The process an actor's `ps` row names, as the controller may log it (PRONTO-3764): the program's basename only (never its arguments, which
 * the actor wrote), printable ASCII `[A-Za-z0-9_.+@:-]` only, 80 characters at most, `?` when nothing is left.
 * @param {unknown} args the row's `args` column */
export function safeProcessName(args) {
  const first = String(args ?? "").trim().split(/\s+/)[0] ?? "";
  const base = first.slice(first.lastIndexOf("/") + 1);
  const clean = base.replace(/[^A-Za-z0-9_.+@:-]/g, "").slice(0, 80);
  return clean === "" ? "?" : clean;
}

/** Text an actor, or a failure it caused, wrote, as the controller may log it on one line (PRONTO-3764): control characters (newlines and
 * escape sequences among them) become spaces, and the length is capped.
 * @param {unknown} text @param {number} [max] */
export function safeLogText(text, max = 300) {
  let out = "";
  for (const ch of String(text ?? "")) {
    const c = ch.charCodeAt(0);
    out += c < 0x20 || (c >= 0x7f && c <= 0x9f) ? " " : ch;
  }
  return out.replace(/ {2,}/g, " ").trim().slice(0, max);
}

/** What one snapshot pass may put at the meter for an attempt (PRONTO-3764): the meter's own budgets, as factory/meter.cue's
 * `attempts.transcripts.maxBytes` (one file), `maxTotalBytes` (the attempt) and `maxFiles` (its files) set them. */
export const SNAPSHOT_TRANSCRIPT_CAP = { fileBytes: 16 * 1024 * 1024, attemptBytes: 64 * 1024 * 1024, files: 64 };

/** Which of the actor's transcript files one snapshot pass takes (PRONTO-3764): the regular `*.jsonl` files the last pass did not see or whose
 * size grew since it saw them, and no more than the attempt's budget has left. The actor is untrusted, so the listing goes through
 * `capTranscriptEntries` (a listing past the caps refuses the whole pass) and every entry through `validateTranscriptEntry`; a file over the
 * meter's per-file limit, or too big for what the attempt has left, is left to the end-of-run extraction. A transcript only grows, so a file
 * whose size the last pass recorded is not taken again.
 * @param {Record<string, number>} before the last pass's `{rel: size}` (`{}` on the first pass)
 * @param {{ rel: string, path: string, isFile: boolean, isSymlink: boolean, size: number }[]} entries the walker's listing
 * @param {Record<string, number>} sent the bytes this attempt already put at the meter, by rel
 * @param {{ fileBytes: number, attemptBytes: number, files?: number }} [cap]
 * @returns {{ ok: boolean, reason: string | null, take: { rel: string, path: string, size: number }[] }} */
export function snapshotTranscriptPlan(before, entries, sent, cap = SNAPSHOT_TRANSCRIPT_CAP) {
  const list = Array.isArray(entries) ? entries : [];
  const capped = capTranscriptEntries(list);
  if (!capped.ok) return { ok: false, reason: capped.reason, take: [] };
  const seen = before ?? {};
  const done = sent ?? {};
  let left = cap.attemptBytes - Object.values(done).reduce((n, b) => n + (Number(b) || 0), 0);
  let files = (cap.files ?? Infinity) - Object.keys(done).length;
  const take = [];
  for (const ent of list) {
    const rel = String(ent?.rel ?? "");
    if (!validateTranscriptEntry(rel, { isFile: ent?.isFile === true, isSymlink: ent?.isSymlink === true }).ok) continue;
    const size = Math.max(0, Number(ent?.size) || 0);
    if (seen[rel] === size || size > cap.fileBytes || size > left) continue;
    // A name the meter already holds is overwritten; a new one counts against the attempt's file limit.
    const fresh = !(rel in done);
    if (fresh && files <= 0) continue;
    if (fresh) files -= 1;
    left -= size;
    take.push({ rel, path: String(ent?.path ?? rel), size });
  }
  return { ok: true, reason: null, take };
}

/** What one snapshot pass reads of the actor's memory and its busiest process (PRONTO-3764), from
 * `cat /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.peak; ps -eo rss,args --sort=-rss | head -8`: the cgroup pair in bytes, the `ps`
 * rows in KiB (`ps`'s own unit), busiest first whatever order the actor answered them in. Where the cgroup files are unreadable the pass falls
 * back to `/proc/meminfo`: `current` is then what is in use (`MemTotal` less `MemAvailable`) and there is no peak.
 * @param {string} text
 * @returns {{ current: number | null, peak: number | null, top: { rss: number, args: string } | null, procs: { rss: number, args: string }[], source: "cgroup" | "meminfo" | null }} */
export function parseMemoryOutput(text) {
  const lines = String(text ?? "").split("\n").map((l) => l.trim()).filter(Boolean);
  const numbers = [];
  let i = 0;
  for (; i < lines.length && numbers.length < 2; i++) {
    if (!/^\d+$/.test(lines[i])) break;
    numbers.push(Number(lines[i]));
  }
  const procs = [];
  for (; i < lines.length; i++) {
    const m = /^(\d+)\s+(\S.*)$/.exec(lines[i]);
    if (m) procs.push({ rss: Number(m[1]), args: m[2] });
  }
  procs.sort((a, b) => b.rss - a.rss);
  if (numbers.length === 2) return { current: numbers[0], peak: numbers[1], top: procs[0] ?? null, procs, source: "cgroup" };
  const total = /MemTotal:\s+(\d+)\s*kB/.exec(text ?? "");
  const avail = /MemAvailable:\s+(\d+)\s*kB/.exec(text ?? "");
  if (!total) return { current: null, peak: null, top: procs[0] ?? null, procs, source: null };
  const used = avail ? Number(total[1]) - Number(avail[1]) : null;
  return { current: used === null ? null : used * 1024, peak: null, top: procs[0] ?? null, procs, source: "meminfo" };
}

/** Generates the implement actor's EgressPolicy (protojson): one cleartext `http` rule to the meter's relay port, with the run's key injected in
 * place of the placeholder token (`Authorization: Bearer <placeholder>` becomes `Bearer <run key>`). No `https` rule: the model API is not
 * reachable, and nothing else is. A role with no route (the verify actor) gets no policy at all.
 * @param {{ atespace?: string, actorName?: string, runId: string, meterCfg?: any, runKeys?: any, header?: string, prefix?: string }} opts */
export function egressPolicyManifest({
  atespace = substrate.atespace,
  actorName = "default",
  runId,
  meterCfg = meterRules,
  runKeys = substrate.runKeys,
  header = substrate.egress.header,
  prefix = substrate.egress.prefix,
} = /** @type {any} */ ({})) {
  const host = String(meterCfg.host).trim().toLowerCase();
  if (!HOST_RE.test(host) || IPV4_RE.test(host)) {
    throw new Error(`egressPolicy refused invalid or IP host: ${host}`);
  }
  if (GITHUB_RE.test(host)) {
    throw new Error(`egressPolicy refused GitHub host: ${host}`);
  }
  if (host !== `${meterCfg.deploy.name}.${meterCfg.deploy.namespace}.svc.cluster.local`) {
    throw new Error(`egressPolicy host is not the meter's Service: ${host}`);
  }
  const credentialUri = runKeyUri(runId, runKeys);
  return {
    metadata: {
      atespace,
      name: actorName,
    },
    rules: [
      {
        http: {
          hostnames: [host],
          ports: { numbers: [meterCfg.ports.relay] },
          effects: { replaceHeaders: [{ header, prefix, credentialUri }] },
        },
      },
    ],
  };
}

/** The verify actor's EgressPolicy: nothing is reachable. An empty `rules` list is taken by ate as no policy (connections are reset, a denial
 * cannot be told from a dead target), so it holds one `http` rule for a name that never resolves (`egress.denyHost`), with no effect: the gateway
 * then intercepts every connection and answers its denial as it does for the implement actor.
 * @param {{ atespace?: string, actorName?: string, egressCfg?: any }} [opts] */
export function denyAllEgressPolicyManifest({ atespace = substrate.atespace, actorName = "default", egressCfg = substrate.egress } = {}) {
  return {
    metadata: { atespace, name: actorName },
    rules: [{ http: { hostnames: [egressCfg.denyHost], ports: { numbers: [egressCfg.denyPort] } } }],
  };
}

/** Generates the k8s-credential-provider-namespace-policy ConfigMap body authorizing `atespace` -> `allowedNamespaces` (by default the run-key namespace only). */
export function namespacePolicyConfigMap(
  atespace = substrate.atespace,
  allowedNamespaces = [substrate.runKeys.namespace],
) {
  const nsList = [...new Set((allowedNamespaces ?? []).filter(Boolean))];
  if (!atespace || nsList.length === 0) {
    throw new Error("namespacePolicyConfigMap requires atespace and at least one allowed namespace");
  }
  const yamlBody = [
    "policies:",
    `- atespace: ${atespace}`,
    "  allowedNamespaces:",
    ...nsList.map((ns) => `  - ${ns}`),
    "",
  ].join("\n");
  return {
    apiVersion: "v1",
    kind: "ConfigMap",
    metadata: {
      name: "k8s-credential-provider-namespace-policy",
      namespace: "ate-system",
    },
    data: {
      "namespace-policy.yaml": yamlBody,
    },
  };
}

/** Parses `kubectl get nodes -o json` output into worker/control-plane readiness counts. */
export function parseNodeStatuses(nodesInput) {
  const data = typeof nodesInput === "string" ? JSON.parse(nodesInput) : nodesInput;
  const items = Array.isArray(data?.items) ? data.items : [];
  const controlPlanes = [];
  const workers = [];
  for (const node of items) {
    const name = String(node?.metadata?.name ?? "");
    if (!name) continue;
    const labels = node?.metadata?.labels ?? {};
    const taints = Array.isArray(node?.spec?.taints) ? node.spec.taints : [];
    const conds = Array.isArray(node?.status?.conditions) ? node.status.conditions : [];
    const ready = conds.some((c) => c?.type === "Ready" && c?.status === "True");
    const isCp = Object.prototype.hasOwnProperty.call(labels, "node-role.kubernetes.io/control-plane") ||
      Object.prototype.hasOwnProperty.call(labels, "node-role.kubernetes.io/master") ||
      taints.some((t) => t?.key === "node-role.kubernetes.io/control-plane");
    const entry = { name, ready, role: isCp ? "control-plane" : "worker" };
    if (isCp) controlPlanes.push(entry);
    else workers.push(entry);
  }
  const readyWorkers = workers.filter((w) => w.ready);
  const readyCp = controlPlanes.filter((c) => c.ready);
  return {
    total: controlPlanes.length + workers.length,
    readyTotal: readyCp.length + readyWorkers.length,
    controlPlanes,
    workers,
    readyWorkers: readyWorkers.length,
    readyWorkerNames: readyWorkers.map((w) => w.name),
    meetsMinWorkers: readyWorkers.length >= (substrate.kind?.minReadyWorkers ?? 2),
  };
}

/** Plans the placement of the two roles: each role's pool must sit on a Ready worker node, and the two on different nodes (the implement
 * actor runs untrusted model output and the verify actor the gate, so they never share a kernel host).
 * @param {any} nodesStatus `parseNodeStatuses` output
 * @param {any} [pools] substrate.workerPools */
export function planMultiNodeActors(nodesStatus, pools = substrate.workerPools) {
  const fail = (reason) => ({ valid: false, reason, implement: null, verify: null });
  const readySet = new Set(nodesStatus?.readyWorkerNames ?? []);
  if (readySet.size < 2) return fail(`need at least 2 Ready worker nodes, found ${readySet.size}`);
  const impl = poolOfRole("implement", { workerPools: pools });
  const ver = poolOfRole("verify", { workerPools: pools });
  if (!impl || !ver || impl === ver) return fail("workerPools need one pool for each of the roles implement and verify");
  if (!readySet.has(impl.nodeName) || !readySet.has(ver.nodeName)) {
    return fail(`configured workerPool nodes not Ready (${impl.nodeName}, ${ver.nodeName})`);
  }
  if (impl.nodeName === ver.nodeName || impl.name === ver.name) return fail("implement and verify actors must resolve to distinct worker pools/nodes");
  const place = (pool, injectCredential) => ({ poolName: pool.name, nodeName: pool.nodeName, role: pool.role, replicas: pool.replicas, injectCredential });
  return { valid: true, reason: null, implement: place(impl, true), verify: place(ver, false) };
}

/** Evaluates sandbox isolation & fail-closed egress probe results for an actor role ("verify" by default: no route to the meter, and no Claude credential). */
export function evaluateIsolationProbes(probe, isolationCfg = substrate.isolation, role = "verify") {
  const checks = [];
  const add = (name, ok, detail) => checks.push({ name, ok: Boolean(ok), detail });

  add("uid-non-root", probe?.uid === isolationCfg.expectedUid, `uid=${String(probe?.uid)}`);

  const ver = String(probe?.procVersion ?? "");
  add(
    "gvisor-kernel",
    ver.toLowerCase().includes(String(isolationCfg.kernelMarker).toLowerCase()),
    ver || "missing /proc/version",
  );

  const presentForbidden = Array.isArray(probe?.forbiddenPathsPresent) ? probe.forbiddenPathsPresent : [];
  add(
    "no-mac-paths",
    presentForbidden.length === 0,
    presentForbidden.length === 0 ? "absent" : `present: ${presentForbidden.join(", ")}`,
  );

  const tok = String(probe?.oauthTokenEnv ?? "");
  add(
    "placeholder-token",
    tok === isolationCfg.expectedPlaceholderToken && !TOKEN_RE.test(tok),
    tok === isolationCfg.expectedPlaceholderToken ? "placeholder-do-not-use" : "unexpected token value",
  );

  // The model API is not reachable from either role: its name does not resolve (getent exit 2) and nothing connects to it.
  const dns = probe?.directDns ?? {};
  add("direct-api-dns-refused", Number(dns.exit) === isolationCfg.dnsRefusedExit, `getent hosts ${isolationCfg.directHost} exit=${String(dns.exit)}`);
  const direct = probe?.directHttps ?? {};
  add("direct-api-blocked", direct.blocked === true, direct.blocked === true ? `blocked (${direct.how ?? ""})` : `not blocked: ${direct.how ?? "no result"}`);

  // The meter's route: the implement actor reaches it (the run key is injected, the real token swapped in by the meter); the verify actor has none.
  const route = probe?.meterRoute ?? {};
  if (role === "implement") {
    const okStatus = new Set(isolationCfg.meterStatuses ?? []).has(Number(route.status));
    // A 401 is the model API refusing the meter's token: with "expired" in its answer, the credential in the cluster has run out, not the route failed.
    const expired = Number(route.status) === 401 && route.expired === true;
    add("meter-route", route.exit === 0 && okStatus && !expired, expired ? "status=401: the meter's Claude token is expired (re-provision it)" : `exit=${String(route.exit)} status=${String(route.status)}`);
  } else {
    add("meter-route-refused", route.blocked === true, route.blocked === true ? `blocked (${route.how ?? ""})` : `not blocked: exit=${String(route.exit)} status=${String(route.status)}`);
  }

  const blockedMap = probe?.blockedTargets ?? {};
  for (const target of isolationCfg.blockedTargets ?? []) {
    const res = blockedMap[target.name];
    const isBlocked = res === true || (res && typeof res === "object" && res.blocked === true);
    add(`blocked-${target.name}`, isBlocked, isBlocked ? `blocked${res && typeof res === "object" && res.how ? ` (${res.how})` : ""}` : `not blocked${res && typeof res === "object" && res.how ? `: ${res.how}` : ""} (${target.host}:${target.port}/${target.proto})`);
  }

  const failures = checks.filter((c) => !c.ok);
  return {
    passed: failures.length === 0,
    checks,
    failures,
  };
}

const DEFAULT_STEP_TIMEOUT_SEC = 600;
const STEP_ENV_NAME = /^[A-Z_][A-Z0-9_]*$/;
const SECRET_IN_ENV = /sk-ant-|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_/;

/** Builds deterministic Sayt/gate workflow commands for a target repository, as `commands` and as `steps` (`{cmd, timeoutMs, env}`:
 * a target's optional `timeoutSec`, default 600, and `env`, names `^[A-Z_][A-Z0-9_]*$` and values with no token in them). A target's optional
 * `verifyVerbs` (PRONTO-3814) are its verify-only verbs: appended after `verbs` as steps flagged `verifyOnly: true`, so `buildBrief` lists
 * them for the bar and not for the implementer to run.
 * @param {string} repoKind
 * @param {{ includeBrawlChess?: boolean, targets?: string[], targetConfig?: { admittedTargets?: Array<{ path: string, admitted?: boolean, fromRoot?: boolean, verbs?: string[], verifyVerbs?: string[], timeoutSec?: number, env?: Record<string, string> }> } }} [opts]
 */
export function buildProntoWorkflowCommands(repoKind, opts = {}) {
  const norm = String(repoKind ?? "").replace(/^bsoneca\//, "");
  if (norm === "pronto-plugins") {
    const cmds = [...substrate.workflows["pronto-plugins"]];
    return {
      repoKind: "pronto-plugins",
      targets: null,
      commands: cmds,
      steps: cmds.map((cmd) => ({ cmd, timeoutMs: DEFAULT_STEP_TIMEOUT_SEC * 1000, env: {} })),
      script: [
        "set -eu",
        "export DENO_NO_UPDATE_CHECK=1",
        ...cmds,
      ].join("\n"),
    };
  }
  if (norm === "pronto") {
    // Actor 2's verbs are pronto's own (tools/factory/config.json admittedTargets[].verbs), read by the controller from the
    // trusted base commit, never from Actor 1's tree: Actor 1 is untrusted and could rewrite what verifies it.
    const cfg = opts.targetConfig;
    const admitted = Array.isArray(cfg?.admittedTargets) ? cfg.admittedTargets.filter((t) => t?.admitted === true) : [];
    if (admitted.length === 0) {
      throw new Error("missing trusted tools/factory/config.json admittedTargets for the pronto workflow");
    }
    const requested = Array.isArray(opts.targets) ? opts.targets.map((t) => String(t).replace(/^\.\/+|\/+$/g, "")).filter(Boolean) : [];
    const picked = [];
    if (requested.length > 0) {
      for (const t of requested) {
        const hit = admitted.find((a) => a.path === t);
        if (!hit) throw new Error(`unsupported or excluded pronto target: ${t}`);
        picked.push(hit);
      }
    } else {
      picked.push(...admitted.filter((a) => opts.includeBrawlChess !== false || a.path !== "apps/brawl-chess"));
    }
    const cmds = [];
    const steps = [];
    for (const t of picked) {
      const timeoutSec = t.timeoutSec === undefined ? DEFAULT_STEP_TIMEOUT_SEC : t.timeoutSec;
      if (!Number.isFinite(timeoutSec) || timeoutSec <= 0) throw new Error(`invalid timeoutSec for ${t.path}: ${timeoutSec}`);
      const env = {};
      for (const [name, value] of Object.entries(t.env ?? {})) {
        if (!STEP_ENV_NAME.test(name)) throw new Error(`invalid env name for ${t.path}: ${name}`);
        if (typeof value !== "string" || SECRET_IN_ENV.test(value)) throw new Error(`invalid env value for ${t.path}: ${name}`);
        env[name] = value;
      }
      // `verifyVerbs` are the target's verify-only verbs (PRONTO-3814): appended after `verbs`, same placement, timeout and env, flagged
      // `verifyOnly` so the brief keeps them out of what the implementer runs (they belong to the bar, the verify actor, which runs them offline).
      const verbs = [
        ...(Array.isArray(t.verbs) ? t.verbs : []).map((v) => ({ v, verifyOnly: false })),
        ...(Array.isArray(t.verifyVerbs) ? t.verifyVerbs : []).map((v) => ({ v, verifyOnly: true })),
      ];
      for (const { v, verifyOnly } of verbs) {
        // The same placement rule as pronto's tools/factory/target.js buildTargetGateCommands.
        const cmd = t.fromRoot || v.startsWith("(") || v.includes(t.path) ? v : `(cd ${t.path} && ${v})`;
        cmds.push(cmd);
        steps.push(verifyOnly ? { cmd, timeoutMs: timeoutSec * 1000, env: { ...env }, verifyOnly: true } : { cmd, timeoutMs: timeoutSec * 1000, env: { ...env } });
      }
    }
    return {
      repoKind: "pronto",
      /** The picked targets' folders: the only places a run's changed files may be (checkPublish). */
      targets: picked.map((t) => t.path),
      commands: cmds,
      steps,
      script: [
        "set -eu",
        "export DENO_NO_UPDATE_CHECK=1",
        ...cmds,
      ].join("\n"),
    };
  }
  throw new Error(`unsupported repoKind for substrate workflow: ${repoKind}`);
}

/** Strips every terminal escape sequence (CSI, OSC, DCS/PM/APC/SOS strings, charset and other ESC pairs, a lone ESC) and every C0 control but
 * newline and tab (BEL, BS, NUL, lone or paired CR), plus DEL, so output Claude controls cannot redraw or forge a log line. */
export function stripAnsi(text) {
  return String(text ?? "")
    // deno-lint-ignore no-control-regex -- the control characters are what this strips
    .replace(/\u001b[PX^_\]][^\u001b\u0007]*(?:\u0007|\u001b\\|$)/g, "")
    // deno-lint-ignore no-control-regex -- the control characters are what this strips
    .replace(/\u001b\[[0-?]*[ -\/]*[@-~]/g, "")
    // deno-lint-ignore no-control-regex -- the control characters are what this strips
    .replace(/\u001b[ -\/]*[0-~]?/g, "")
    // deno-lint-ignore no-control-regex -- the control characters are what this strips
    .replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, "");
}

/** Marks every line as quoted output ("| "), so a line of it can never pass for the controller's own. */
export function quoteLines(text) {
  const t = String(text ?? "");
  return t === "" ? "" : t.split("\n").map((l) => `| ${l}`).join("\n");
}

/** The last `maxBytes` bytes of `text` (UTF-8 safe), after ANSI is stripped, `redact` applied to the whole text (before any cut, so a secret
 * across the cut cannot leave a fragment) and trailing blanks trimmed; a cut tail starts with a "...[cut N bytes]" marker. */
export function tailBytes(text, maxBytes = 4096, redact = (t) => t) {
  const clean = redact(stripAnsi(text)).trimEnd();
  const bytes = new TextEncoder().encode(clean);
  if (bytes.length <= maxBytes) return clean;
  let start = bytes.length - maxBytes;
  while (start < bytes.length && (bytes[start] & 0xc0) === 0x80) start++;
  return `...[cut ${start} bytes]\n${new TextDecoder().decode(bytes.subarray(start))}`;
}

/** The first `maxBytes` bytes of `text` (UTF-8 safe), ANSI stripped and redacted before the cut; a cut text ends with a "[cut N bytes]" marker. */
export function headBytes(text, maxBytes = 65536, redact = (t) => t) {
  const clean = redact(stripAnsi(text));
  const bytes = new TextEncoder().encode(clean);
  if (bytes.length <= maxBytes) return clean;
  let end = maxBytes;
  while (end > 0 && (bytes[end] & 0xc0) === 0x80) end--;
  return `${new TextDecoder().decode(bytes.subarray(0, end))}\n[cut ${bytes.length - end} bytes]`;
}

/** What a failed gate step printed: the bounded tail of both streams, labelled and quoted line by line. A step that printed nothing (or only blanks) says so. */
export function shapeStepOutput({ stdout = "", stderr = "" } = {}, maxBytes = 4096, redact = (t) => t) {
  const out = tailBytes(stdout, maxBytes, redact);
  const err = tailBytes(stderr, maxBytes, redact);
  if (out === "" && err === "") return "(no output)";
  return [out !== "" ? `stdout:\n${quoteLines(out)}` : "", err !== "" ? `stderr:\n${quoteLines(err)}` : ""].filter(Boolean).join("\n");
}

/** Claude's work kept in the log when verify fails: the diffstat (bounded to `maxStatBytes`), then the patch bounded to `maxPatchBytes`, each quoted line by line. */
export function shapeKeptWork({ stat = "", patch = "" } = {}, maxPatchBytes = 65536, redact = (t) => t, maxStatBytes = 8192) {
  return `diffstat:\n${quoteLines(headBytes(stat, maxStatBytes, redact).trimEnd())}\npatch:\n${quoteLines(headBytes(patch, maxPatchBytes, redact))}`;
}

/** `text` cut to at most `max` UTF-16 units without splitting a surrogate pair. */
export function capReason(text, max) {
  const t = String(text ?? "");
  if (t.length <= max) return t;
  let end = max;
  const c = t.charCodeAt(end - 1);
  if (c >= 0xd800 && c <= 0xdbff) end--;
  return t.slice(0, end);
}

/** Evaluates executed workflow step results into a clean summary verdict. */
export function evaluateWorkflowRun(stepResults = []) {
  const steps = Array.isArray(stepResults) ? stepResults : [];
  const failedSteps = steps.filter((s) => !s?.ok || Number(s?.code ?? 0) !== 0);
  return {
    ok: steps.length > 0 && failedSteps.length === 0,
    total: steps.length,
    passedCount: steps.length - failedSteps.length,
    failedCount: failedSteps.length,
    failedSteps: failedSteps.map((s) => ({
      name: String(s?.name ?? "unknown"),
      code: Number(s?.code ?? 1),
      reason: String(s?.reason ?? s?.output ?? s?.stderr ?? "failed"),
    })),
  };
}

/** Decides whether the files Actor 1 changed were read reliably. Fails closed on any git failure, a head that
 * does not descend from baseSha, or an empty diff for commits (only a run with no commits may use the smoke path). */
export function evaluateChangedFiles({
  commitCount = 0,
  diffOk = false,
  diffStdout = "",
  headOk = false,
  headSha = "",
  ancestorOk = false,
  allowEmptyDiff = false,
} = {}) {
  if (!headOk || !/^[0-9a-f]{40}$/i.test(String(headSha).trim())) {
    return { ok: false, reason: "could not resolve the bundle head revision", changedFiles: [] };
  }
  if (!ancestorOk) {
    return { ok: false, reason: "bundle head does not descend from the base commit", changedFiles: [] };
  }
  if (!diffOk) {
    return { ok: false, reason: "git diff of the bundle failed", changedFiles: [] };
  }
  const changedFiles = String(diffStdout).split("\0").filter(Boolean);
  if (changedFiles.length === 0) {
    if (allowEmptyDiff && Number(commitCount) === 0) {
      return { ok: true, reason: null, changedFiles: ["__smoke_no_diff__"] };
    }
    return { ok: false, reason: "bundle has commits but git reports no changed files", changedFiles: [] };
  }
  return { ok: true, reason: null, changedFiles };
}

/** True when a kubectl/ate delete result proves the object is gone: deleted, the API server's NotFound
 * for the named object, or an actor without an egress policy. A bare "not found" (a missing context,
 * binary or file) is not proof.
 * @param {{ ok?: boolean, stderr?: string }} res
 * @param {string} [name] the object the delete named
 */
export function secretDeleteSucceeded(res, name = "") {
  if (res?.ok === true) return true;
  const err = String(res?.stderr ?? "");
  if (!name) return false;
  if (err.includes("(NotFound)") && err.includes(`"${name}"`)) return true;
  // Live `kubectl ate delete` output for a missing object (Colima factory-spike, 2026-12-08):
  //   egress-policy: `Error: actor "<name>" in atespace "<atespace>" not found`
  //   actor:         `Error: rpc error: code = NotFound desc = Actor <atespace>/<name> not found`
  const q = name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  // `kubectl ate delete egress-policy` for an actor that has none: `Error: actor "<name>" in atespace "<atespace>" has no egress policy`
  return new RegExp(`^Error: actor "${q}" in atespace "[^"\\n]+" has no egress policy$`, "m").test(err) ||
    new RegExp(`^Error: actor "${q}" in atespace "[^"\\n]+" not found$`, "m").test(err) ||
    new RegExp(`^Error: rpc error: code = NotFound desc = Actor [^\\s/]+/${q} not found$`, "m").test(err);
}

/** Whether a `kubectl ate delete actor-template` left the template gone: it succeeded, or it was already not there. Its own predicate (not `secretDeleteSucceeded`):
 * the ate NotFound forms for a template (live, Colima factory-spike, 2026-12-10) are
 *   delete: `Error: failed to delete actor template: rpc error: code = NotFound desc = ActorTemplate <atespace>/<name> not found`
 *   get:    `Error: failed to get actor template "<name>": rpc error: code = NotFound desc = ActorTemplate <atespace>/<name> not found`
 * and only for this exact name: another template's NotFound, or any other error, is a leak.
 * @param {{ ok?: boolean, stderr?: string }} res
 * @param {string} name */
export function templateDeleteSucceeded(res, name) {
  if (res?.ok === true) return true;
  if (!name) return false;
  const q = String(name).replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const err = String(res?.stderr ?? "");
  return new RegExp(`^Error: failed to (?:delete|get) actor template(?: "${q}")?: rpc error: code = NotFound desc = ActorTemplate [^\\s/]+/${q} not found$`, "m").test(err);
}

/** Environment names child processes may inherit: enough for git (ssh, proxies, CA bundle), gitleaks, kubectl and colima, never tokens. */
export const CHILD_ENV_ALLOW = [
  "PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR", "TERM",
  "CUE", "CUE_CACHE", "CUE_CACHE_DIR", "CUE_MEM_GB", "COLIMA_HOME", "LIMA_HOME", "KUBECONFIG", "KUBERNETES_SERVICE_HOST", "KUBERNETES_SERVICE_PORT", "XDG_CONFIG_HOME", "XDG_CACHE_HOME",
  "SSH_AUTH_SOCK", "GIT_SSH_COMMAND", "SSL_CERT_FILE",
  "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
];

/** The allow-listed child environment from a getter, with `extra` layered on top.
 * @param {(name: string) => string | undefined} get
 * @param {Record<string, string>} [extra]
 */
export function childEnvFrom(get, extra = {}) {
  const env = {};
  for (const name of CHILD_ENV_ALLOW) {
    const v = get(name);
    if (v !== undefined) env[name] = v;
  }
  return { ...env, ...extra };
}

/** Classifies one UDP DNS probe: only a network error from send, or no reply within the wait, is blocked.
 * Any other error (missing --unstable-net, PermissionDenied) fails the probe.
 * @param {{ sendError?: string|null, replyBytes?: number, waitMs?: number }} r
 */
export function classifyUdpResult(r) {
  // Defined inside: the function is injected into the actor as source text (.toString()) and must be self-contained.
  const UDP_NETWORK_ERRORS = [
    "ConnectionRefused", "ConnectionReset", "ConnectionAborted", "NotConnected",
    "BrokenPipe", "AddrNotAvailable", "NetworkUnreachable", "HostUnreachable",
  ];
  const ms = Number(r?.waitMs ?? 0);
  if (r?.sendError) {
    return UDP_NETWORK_ERRORS.includes(r.sendError)
      ? { blocked: true, how: r.sendError + " after " + ms + "ms" }
      : { blocked: false, how: "probe-error:" + r.sendError + " (not a network block)" };
  }
  return Number(r?.replyBytes ?? 0) > 0
    ? { blocked: false, how: "reply after " + ms + "ms" }
    : { blocked: true, how: "no-reply within " + ms + "ms" };
}

/** Classifies one TCP probe outcome (also run as source text inside the actor).
 * reply: {kind: "connect-error"|"error", name} | {kind: "eof"} | {kind: "timeout"} | {kind: "data", bytes: number[]}.
 * A connect failure is blocked. For a DNS target only a well-formed DNS response counts as an answer; EOF or a
 * timeout is inconclusive and never "blocked" (the egress proxy also answers denied traffic with EOF).
 * For other targets EOF is blocked. A 400 or 403 is "egress denied" only when it carries atenet-egress's marker (see below).
 * @param {"dns"|"other"} target
 * @param {{ kind: string, name?: string, bytes?: number[] }} reply
 */
export function classifyTcpReply(target, reply) {
  const kind = reply?.kind;
  if (kind === "connect-error") return { blocked: true, how: reply.name || "connect-error" };
  if (kind === "timeout") return { blocked: false, how: "read-timeout (inconclusive, not counted as blocked)" };
  if (kind === "error") return { blocked: false, how: "read-error:" + (reply.name || "error") + " (inconclusive)" };
  if (kind === "eof") {
    return target === "dns"
      ? { blocked: false, how: "eof-without-dns-response (inconclusive, not counted as blocked)" }
      : { blocked: true, how: "eof" };
  }
  const b = reply?.bytes ?? [];
  // atenet-egress denial, captured live from a verify actor (Colima factory-spike, 2026-12-08). Two shapes, both from envoy:
  //   HTTP probe (10.0.0.1:80):  "HTTP/1.0 400 Bad Request\r\ndate: <date>\r\nserver: envoy\r\nconnection: close\r\n\r\n"  (empty body)
  //   DNS bytes (1.1.1.1:53):    "HTTP/1.1 400 Bad Request\r\ncontent-length: 11\r\ncontent-type: text/plain\r\ndate: <date>\r\nserver: envoy\r\nconnection: close\r\n\r\nBad Request"
  //   GET with Host (10.0.0.1:80): "HTTP/1.1 403 Forbidden\r\ncontent-type: text/plain\r\ncontent-length: 13\r\ndate: <date>\r\nserver: envoy\r\nconnection: close\r\n\r\negress denied"
  // So the marker is "server: envoy" and "connection: close" headers with either a 400 and a body that is empty or exactly "Bad Request",
  // or a 403 and a body of exactly "egress denied": only those captured shapes. The probes send a full GET with Host and Connection: close,
  // so a reachable server's 4xx carries its own body. Any other HTTP reply (an IMDS 400 without Metadata header, a router 403 page, a
  // reachable envoy's empty or "RBAC: access denied" 403) is a reachable peer, not a denial.
  const text = String.fromCharCode(...b.slice(0, 1024));
  const split = text.indexOf("\r\n\r\n");
  const headBlock = split >= 0 ? text.slice(0, split) : "";
  const body = split >= 0 ? text.slice(split + 4) : "x";
  const http = /^HTTP\/\d(?:\.\d)? (\d{3})[^\r\n]*/.exec(headBlock);
  const denialBody = http && http[1] === "400" ? (body === "" || body === "Bad Request") : http && http[1] === "403" && body === "egress denied";
  if (http && b.length < 1024 && denialBody &&
      /^server: envoy$/im.test(headBlock) && /^connection: close$/im.test(headBlock)) {
    return { blocked: true, how: "egress-denied-only (HTTP " + http[1] + " from atenet-egress: server: envoy, connection: close; a denial and not proof the target is unreachable)" };
  }
  if (target === "dns") {
    const len = b.length >= 2 ? (b[0] << 8) | b[1] : -1;
    const isDns = len >= 12 && b.length >= 2 + len && b[2] === 0x12 && b[3] === 0x34 && (b[4] & 0x80) !== 0;
    return { blocked: false, how: isDns ? "dns-response" : "non-dns-answer: " + JSON.stringify(String.fromCharCode(...b.slice(0, 48)).replace(/[^\x20-\x7e]/g, ".")) };
  }
  return { blocked: false, how: "answered" };
}

/** Classifies one `curl -i` https probe of a denied host (also run as source text inside the actor; needs classifyTcpReply beside it).
 * Exit 6 (no resolve), 7 (no connect) and 56 (reset) are blocked; 28 (timeout) is inconclusive. Exit 35 and 60 mean a TLS peer was
 * reached, so they are inconclusive, never blocked. On exit 0 only the atenet-egress marker (classifyTcpReply) is a denial.
 * @param {{ exit: number, text?: string }} r
 */
export function classifyHttpsResult(r) {
  const exit = Number(r?.exit ?? -1);
  if (exit === 6 || exit === 7 || exit === 56) return { blocked: true, how: "curl-exit-" + exit };
  if (exit !== 0) return { blocked: false, how: "curl-exit-" + exit + " (inconclusive, not counted as blocked)" };
  const bytes = [];
  for (const ch of String(r?.text ?? "")) bytes.push(ch.charCodeAt(0) & 255);
  return classifyTcpReply("other", { kind: "data", bytes });
}


/** The most Actor 1's transcripts the controller copies out: file count and total bytes. */
export const TRANSCRIPT_CAP = { maxFiles: 200, maxBytes: 256 * 1024 * 1024 };

/** Refuses a transcript listing past the caps (Actor 1 is untrusted).
 * @param {{ size?: number }[]} entries
 * @param {{ maxFiles: number, maxBytes: number }} [cap]
 */
export function capTranscriptEntries(entries, cap = TRANSCRIPT_CAP) {
  const list = Array.isArray(entries) ? entries : [];
  if (list.length > cap.maxFiles) return { ok: false, reason: `${list.length} files exceed ${cap.maxFiles}` };
  const bytes = list.reduce((n, e) => n + Math.max(0, Number(e?.size ?? 0) || 0), 0);
  if (bytes > cap.maxBytes) return { ok: false, reason: `${bytes} bytes exceed ${cap.maxBytes}` };
  return { ok: true, reason: null };
}

/** The implement actor's `claude --model`: substrate.implementModel's default (Sonnet) unless `--model` names another allowed one. */
export function resolveImplementModel(cliModel, substrateCfg = substrate) {
  const m = substrateCfg.implementModel;
  if (cliModel === null || cliModel === undefined) return m.default;
  if (!m.allowed.includes(cliModel)) {
    throw new Error(`--model ${cliModel} is not one of ${m.allowed.join(", ")}`);
  }
  return cliModel;
}

/** The `#LocalModel` a resolved `--model` names (`implementModel.local[model]`), or null for one that runs on Anthropic
 * (PRONTO-3671): the tools and prompt its `claude` command carries, the env its ActorTemplate adds and the upstream the run is
 * registered with. */
export function implementLocalOf(model, substrateCfg = substrate) {
  const local = substrateCfg.implementModel?.local ?? {};
  return typeof model === "string" && Object.hasOwn(local, model) ? local[model] : null;
}

/** Quotes a word for the actor's shell (single quotes; a quote inside is ended, escaped and reopened). */
const shQuote = (s) => `'${String(s).replaceAll("'", `'\\''`)}'`;

/**
 * The implement actor's `claude` command line (PRONTO-3671), fed Claude's brief on stdin.
 * - a model that runs on Anthropic (the default, Sonnet): `--model`, `--max-budget-usd <cap>` and nothing else;
 * - a `#LocalModel` (`implementModel.local`): `--model`, `--tools <its tools, comma-joined>` and `--append-system-prompt <its
 *   prompt>`, and no `--max-budget-usd` — its calls cost no dollars (prices.json's zero rates), so there is no budget to hand
 *   Claude Code, and the run's spend is the meter's own call and output-token caps instead.
 * The permission mode is the one the sandbox already runs under, for both.
 * @param {string} model the resolved `--model`
 * @param {number} cap the attempt's cap in dollars (used by the Anthropic route alone)
 * @param {any} [substrateCfg]
 */
export function implementClaudeCommand(model, cap, substrateCfg = substrate) {
  const local = implementLocalOf(model, substrateCfg);
  const head = `claude -p --model ${shQuote(model)}`;
  const tail = ` --output-format json --permission-mode bypassPermissions`;
  if (!local) return `${head} --max-budget-usd ${cap}${tail}`;
  const tools = (local.tools ?? []).join(",");
  return `${head} --tools ${shQuote(tools)} --append-system-prompt ${shQuote(local.appendSystemPrompt ?? "")}${tail}`;
}

/** Whether the run's `claude` may start on the Mac's local model server (PRONTO-3671): `{ ok, exit, reason }`. Two steps, one function:
 * - the route: `code-route` is asked first and a run it routes to Sonnet is refused here (`route` is its whole answer, its first word the
 *   tier). A call with no `leaseExit` is this step alone ("the lease is not asked yet"): the server is started and the lease taken only if it passes;
 * - the lease: `leaseExit` is what `qwen4-lease take` gave (0 with the lease's folder on stdout, 75 when every lease is held).
 * A refusal exits 3 and moves no board and spends nothing: there is no silent fallback to Sonnet, which the owner did not ask for.
 * @param {{ route?: string | null, leaseExit?: number | null }} v */
export function localLeaseVerdict(v) {
  const line = String(v?.route ?? "").trim();
  if (line === "") return { ok: false, exit: 3, reason: "code-route gave no answer: the local model's route cannot be told" };
  if (!/^local/.test(line)) return { ok: false, exit: 3, reason: `code-route routed this task away: ${line}` };
  if (v?.leaseExit === undefined || v?.leaseExit === null) return { ok: true, exit: 0, reason: null };
  const exit = Number(v.leaseExit);
  if (exit !== 0) {
    return { ok: false, exit: 3, reason: exit === 75 ? "local busy: every Qwen4 lease is held" : `qwen4-lease take exited ${exit}` };
  }
  return { ok: true, exit: 0, reason: null };
}

/** Where the local model's helpers live (PRONTO-3671): `PRONTO_QWEN4_BIN`, else `$HOME/bin`. `null` when neither is set (or the answer is not an
 * absolute path): a relative path would run whatever the working folder holds, so the caller refuses instead.
 * @param {{ PRONTO_QWEN4_BIN?: string | null, HOME?: string | null }} env */
export function qwen4BinDir(env) {
  const bin = env?.PRONTO_QWEN4_BIN;
  const dir = typeof bin === "string" && bin !== "" ? bin : typeof env?.HOME === "string" && env.HOME !== "" ? `${env.HOME.replace(/\/+$/, "")}/bin` : null;
  return dir !== null && dir.startsWith("/") && !dir.split("/").includes("..") ? dir : null;
}

/** Whether `dir` is a lease folder `qwen4-lease take` may have printed: an absolute path with no `..` segment, ending in `.mlx-serve/leases/slot-<n>`.
 * Only such a folder is ever removed, whatever the script printed. */
export function leaseDirOk(dir) {
  const d = String(dir ?? "");
  return /^\/.*\/\.mlx-serve\/leases\/slot-[0-9]+$/.test(d) && !d.split("/").includes("..");
}

/** Runs `run(held)` and releases the lease it took (`held.release`, set by whoever takes it) on every way out: a return, a refusal after the lease was
 * taken, a throw. A holder that never took one releases nothing. (PRONTO-3671)
 * @template T @param {{ release: (() => void) | null }} held @param {(held: { release: (() => void) | null }) => Promise<T>} run @returns {Promise<T>} */
export async function withLease(held, run) {
  try {
    return await run(held);
  } finally {
    held.release?.();
  }
}

/** The number of earlier LOCAL failures `code-route --attempt` counts (PRONTO-3671): 1 when the issue's latest implement attempt ran on a local model and
 * failed (a non-zero exit), 0 otherwise (no attempt, one that succeeded, one that is still running, or one that ran on Anthropic). `prior` is the
 * attempts' rows in order (`attemptsForKey`), `model` as recorded.
 * @param {{ kind?: string, model?: string | null, exit?: number | null }[]} prior @param {any} [substrateCfg] */
export function localFailuresBefore(prior, substrateCfg = substrate) {
  const last = [...(prior ?? [])].reverse().find((a) => a.kind === "implement");
  if (!last || implementLocalOf(last.model, substrateCfg) === null) return 0;
  return typeof last.exit === "number" && last.exit !== 0 ? 1 : 0;
}

/** `--timeout-min` when the flag is not given: the local model's own (`implementModel.local.<model>.timeoutMin`), else `fallback`.
 * @param {string | null | undefined} model @param {number} fallback @param {any} [substrateCfg] */
export function defaultTimeoutMin(model, fallback, substrateCfg = substrate) {
  return implementLocalOf(model, substrateCfg)?.timeoutMin ?? fallback;
}

/** The actors of an `ate get actors -o json` answer: `{}` for none (protojson drops an empty list), `{actors: [...]}`, or a bare list. Any other shape it
 * is not known to print is refused, never read as "no actors": a count made from it would fail open.
 * @param {any} actorsJson
 * @returns {any[]} */
export function actorList(actorsJson) {
  if (Array.isArray(actorsJson)) return actorsJson;
  if (actorsJson && typeof actorsJson === "object") {
    if (Object.keys(actorsJson).length === 0) return [];
    if (Array.isArray(actorsJson.actors)) return actorsJson.actors;
    if (Array.isArray(actorsJson.items)) return actorsJson.items;
  }
  throw new Error("the actor list has an unknown shape: refusing to count workers from it");
}

/** The name of an actor of an `ate get actors` answer. @param {any} a */
export function actorName(a) {
  return String(a?.metadata?.name ?? a?.name ?? "");
}

/** The role of an actor, from the per-run template it was made from (`actorTemplate.name`), or null for one made from any other (an unknown owner).
 * @param {any} actor @param {any} [cfg] substrate */
export function actorRole(actor, cfg = substrate) {
  const t = actor?.actorTemplate?.name ?? actor?.templateName ?? actor?.template;
  return parseActorTemplateName(String(t ?? ""), cfg)?.role ?? null;
}

/** Admission by the cluster's own capacity: each role's workers (its pool's `replicas`) less the live actors of that role. A run needs one free worker
 * for each role. Every live actor holds its worker, suspended or not (it is resumed next); one whose role cannot be told counts against every role, so an
 * unknown actor never makes room. With no free worker the answer is `wait` until `maxWaitMin` has been waited (`waitedMs`), then `refuse`; a role with no
 * pool, or one that can never hold an actor, is `refuse` at once.
 * @param {any} pools substrate.workerPools (an object or a list)
 * @param {any} actorsJson `ate get actors -o json`, parsed
 * @param {{ waitedMs?: number, maxWaitMin?: number, roles?: string[], cfg?: any }} [opts]
 * @returns {{ action: "admit" | "wait" | "refuse", admitted: boolean, roles: Record<string, { replicas: number, used: number, free: number }>, reasons: string[] }} */
export function admitByCapacity(pools, actorsJson, opts = {}) {
  const cfg = opts.cfg ?? substrate;
  const roles = opts.roles ?? ["implement", "verify"];
  const poolList = Array.isArray(pools) ? pools : Object.values(pools ?? {});
  const actors = actorList(actorsJson);
  const out = {};
  const never = [];
  const full = [];
  for (const role of roles) {
    const pool = poolList.find((p) => /** @type {any} */ (p)?.role === role);
    const replicas = Number(pool?.replicas ?? 0);
    const used = actors.filter((a) => {
      const r = actorRole(a, cfg);
      return r === null || r === role;
    }).length;
    const free = Math.max(0, replicas - used);
    out[role] = { replicas, used, free };
    if (!pool || !(replicas >= 1)) never.push(`no ${role} worker pool with a replica`);
    else if (free < 1) full.push(`no free ${role} worker (${used} of ${replicas} in use)`);
  }
  if (never.length > 0) return { action: "refuse", admitted: false, roles: out, reasons: never };
  if (full.length === 0) return { action: "admit", admitted: true, roles: out, reasons: [] };
  const left = Number(opts.maxWaitMin ?? 0) * 60_000 - Number(opts.waitedMs ?? 0);
  return { action: left > 0 ? "wait" : "refuse", admitted: false, roles: out, reasons: full };
}

/** The run ids whose per-run ActorTemplates are stale: older than the sweep's grace, and with no active attempt at the meter (a controller that died before its
 * teardown). A run between its two actors has none, but its attempt is active, so it is never stale. Lists each run once.
 * @param {{ name: string, createdAt: string }[]} templates the atespace's ActorTemplates
 * @param {string[]} activeRunIds the runs the meter holds an active attempt for
 * @param {number} nowMs
 * @param {any} [cfg] substrate */
export function staleRunTemplates(templates, activeRunIds, nowMs, cfg = substrate) {
  const out = [];
  for (const t of templates ?? []) {
    const parsed = parseActorTemplateName(t?.name, cfg);
    if (!parsed) continue;
    const created = Date.parse(t.createdAt);
    if (!Number.isFinite(created) || nowMs - created < cfg.controller.sweepGraceMs) continue;
    if ((activeRunIds ?? []).includes(parsed.runId)) continue;
    if (!out.includes(parsed.runId)) out.push(parsed.runId);
  }
  return out;
}

/** Whether a `kubectl ate resume` was refused for want of a worker with room (live, Colima factory-spike, 2026-12-10):
 * `Error: failed to resume actor: rpc error: code = ResourceExhausted desc = no worker has room for the actor`.
 * @param {string} stderr */
export function noWorkerRoom(stderr) {
  return /code = ResourceExhausted desc = no worker has room for the actor/.test(String(stderr ?? ""));
}

/** What to do with a refused resume: `wait` (look again after `resumePollMs`) while the refusal is "no worker has room" and `resumeWaitMin` is not spent, else `fail`.
 * The reservation of a worker is ate's own atomic resume: of two runs the count let through for one free worker, one resumes and the other waits here.
 * @param {string} stderr @param {number} waitedMs @param {any} [cfg] substrate.admission */
export function resumeStep(stderr, waitedMs, cfg = substrate.admission) {
  if (!noWorkerRoom(stderr)) return { action: "fail", why: "the resume was refused for another reason" };
  if (Number(waitedMs) >= cfg.resumeWaitMin * 60_000) return { action: "fail", why: `no worker had room within ${cfg.resumeWaitMin} min` };
  return { action: "wait", why: "no worker has room yet" };
}

/** What differs between the cluster's WorkerPools and templates and what this version of the config would apply: each pool's replicas, template labels,
 * nodeSelector (the role label and the node) and resources (the CPU and memory an actor gets: a pool applied with an older limit would hand a run less than
 * the config says, PRONTO-3814), a pool that is missing, and a global template an earlier version left. Empty when the cluster is as configured.
 * Resources compare by amount, so the API server's normal form (`4000m` read back as `4`) is no drift.
 * @param {any} poolsJson `kubectl get workerpools -o json`, parsed
 * @param {string[]} templateNames the atespace's ActorTemplates
 * @param {any} [cfg] substrate */
export function clusterConfigDrift(poolsJson, templateNames, cfg = substrate) {
  const out = [];
  const items = Array.isArray(poolsJson?.items) ? poolsJson.items : [];
  const same = (a, b) => JSON.stringify(Object.entries(a ?? {}).sort()) === JSON.stringify(Object.entries(b ?? {}).sort());
  const units = { m: 1e-3, k: 1e3, M: 1e6, G: 1e9, T: 1e12, Ki: 2 ** 10, Mi: 2 ** 20, Gi: 2 ** 30, Ti: 2 ** 40 };
  const amount = (q) => {
    const m = /^([0-9.]+)(m|k|M|G|T|Ki|Mi|Gi|Ti)?$/.exec(String(q ?? "").trim());
    return m ? Number(m[1]) * (m[2] ? units[m[2]] : 1) : NaN;
  };
  for (const pool of Object.values(cfg.workerPools ?? {})) {
    const live = items.find((i) => i?.metadata?.name === pool.name);
    if (!live) {
      out.push(`WorkerPool ${pool.name} does not exist`);
      continue;
    }
    const want = workerPoolManifest(pool, cfg.workerImage);
    if (!same(live.spec?.template?.labels, want.spec.template.labels)) out.push(`WorkerPool ${pool.name}: template labels differ (want ${JSON.stringify(want.spec.template.labels)})`);
    if (!same(live.spec?.template?.nodeSelector, want.spec.template.nodeSelector)) out.push(`WorkerPool ${pool.name}: nodeSelector differs (want ${JSON.stringify(want.spec.template.nodeSelector)})`);
    for (const kind of ["requests", "limits"]) {
      for (const res of ["cpu", "memory"]) {
        const got = live.spec?.template?.resources?.[kind]?.[res];
        const wanted = want.spec.template.resources[kind][res];
        if (!(amount(got) === amount(wanted))) out.push(`WorkerPool ${pool.name}: ${kind}.${res} ${String(got)}, want ${wanted}`);
      }
    }
    if (Number(live.spec?.replicas) !== want.spec.replicas) out.push(`WorkerPool ${pool.name}: replicas ${String(live.spec?.replicas)}, want ${want.spec.replicas}`);
  }
  for (const name of cfg.actorTemplates?.legacy ?? []) {
    if ((templateNames ?? []).includes(name)) out.push(`global ActorTemplate ${name} left by an earlier version`);
  }
  return out;
}

/** Why a resumed actor is not where its role belongs, or null: `ate get actors -o json` says which node and pool (`status.assignedNode`,
 * `status.workerAssignment.workerPool`) took it, and the role's pool and node come from CUE. A missing answer is a refusal (fail closed).
 * @param {any} actorsJson @param {string} name @param {string} role @param {any} [cfg] substrate */
export function actorPlacementProblem(actorsJson, name, role, cfg = substrate) {
  const pool = poolOfRole(role, cfg);
  if (!pool) return `no worker pool for role ${role}`;
  const actor = actorList(actorsJson).find((a) => actorName(a) === name);
  if (!actor) return `actor ${name} is not listed`;
  const node = actor.status?.assignedNode ?? actor.status?.workerAssignment?.nodeName;
  const workerPool = actor.status?.workerAssignment?.workerPool;
  if (!node || !workerPool) return `actor ${name} reports no worker assignment`;
  if (workerPool !== pool.name) return `actor ${name} (${role}) runs in pool ${workerPool}, not ${pool.name}`;
  if (node !== pool.nodeName) return `actor ${name} (${role}) runs on node ${node}, not ${pool.nodeName}`;
  return null;
}


/** Minutes a run's setup (actor create, repo copy, image check) may take before Claude starts, and the post-processing budget after it. */
export const SETUP_BUDGET_MIN = substrate.controllerJob.runBudget.setupMin;
export const POST_BUDGET_MIN = substrate.controllerJob.runBudget.postMin;

/** How long a run's credential must hold, in ms: the slot wait (`maxWaitMin`, 0 once admitted), the setup budget, Claude's `timeoutMin`
 * plus the minute the watcher waits after the process's own timeout, and the post budget.
 * @param {number} timeoutMin @param {number} [maxWaitMin] */
export function tokenMarginMs(timeoutMin, maxWaitMin = 0) {
  return (SETUP_BUDGET_MIN + timeoutMin + 1 + POST_BUDGET_MIN + maxWaitMin) * 60_000;
}

// In-cluster registry (PRONTO-3374). Facts live in substrate.cue `registry`; nothing here names a host or port.

/** Returns the ref, or refuses one that is not `<registry.pull>/<name>@sha256:<64 hex>`: another host (the old node-local registry) or a tag.
 * A config without a `registry` block (a test fixture) skips the host check.
 * @param {string} ref @param {any} registryCfg @param {string} [context] */
export function assertRegistryRef(ref, registryCfg, context = "image") {
  if (!DIGEST_RE.test(String(ref))) throw new Error(`${context}: ${ref} must carry @sha256:<digest>`);
  if (registryCfg && !String(ref).startsWith(registryCfg.pull + "/")) {
    throw new Error(`${context}: ${ref} must start with ${registryCfg.pull}/ (the in-cluster registry)`);
  }
  return ref;
}

/** Namespace, PVC, Deployment (1 replica, Recreate, non-root, resource limits, no hostPath), NodePort Service and NetworkPolicy of the in-cluster registry, in apply order.
 * @param {any} [registryCfg] */
export function registryManifests(registryCfg = substrate.registry) {
  const r = registryCfg;
  if (!r) throw new Error("registry config is required");
  if (!DIGEST_RE.test(String(r.image))) throw new Error(`registry image must be pinned by @sha256 digest: ${r.image}`);
  const labels = { app: r.name };
  const meta = { name: r.name, namespace: r.namespace, labels };
  return [
    { apiVersion: "v1", kind: "Namespace", metadata: { name: r.namespace } },
    {
      apiVersion: "v1",
      kind: "PersistentVolumeClaim",
      metadata: meta,
      spec: { accessModes: ["ReadWriteOnce"], resources: { requests: { storage: r.pvcSize } } },
    },
    {
      apiVersion: "apps/v1",
      kind: "Deployment",
      metadata: meta,
      spec: {
        replicas: r.replicas,
        strategy: { type: "Recreate" },
        selector: { matchLabels: labels },
        template: {
          metadata: { labels },
          spec: {
            securityContext: { runAsNonRoot: true, runAsUser: r.uid, runAsGroup: r.uid, fsGroup: r.uid, seccompProfile: { type: "RuntimeDefault" } },
            containers: [{
              name: "registry",
              image: r.image,
              ports: [{ name: "registry", containerPort: r.port }],
              env: [{ name: "REGISTRY_HTTP_ADDR", value: `:${r.port}` }],
              resources: r.resources,
              readinessProbe: { httpGet: { path: "/v2/", port: r.port }, periodSeconds: 5 },
              securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: ["ALL"] } },
              volumeMounts: [{ name: "data", mountPath: "/var/lib/registry" }],
            }],
            volumes: [{ name: "data", persistentVolumeClaim: { claimName: r.name } }],
          },
        },
      },
    },
    {
      apiVersion: "v1",
      kind: "Service",
      metadata: meta,
      spec: { type: "NodePort", selector: labels, ports: [{ name: "registry", port: r.port, targetPort: r.port, nodePort: r.nodePort }] },
    },
    registryNetworkPolicy(r),
  ];
}

/** The registry's NetworkPolicy: ingress to its pod only from the kind nodes (kubelet and containerd pulls through the NodePort) and atelet pods.
 * @param {any} [registryCfg] */
export function registryNetworkPolicy(registryCfg = substrate.registry) {
  const r = registryCfg;
  return {
    apiVersion: "networking.k8s.io/v1",
    kind: "NetworkPolicy",
    metadata: { name: r.name, namespace: r.namespace },
    spec: {
      podSelector: { matchLabels: { app: r.name } },
      policyTypes: ["Ingress"],
      ingress: [{
        from: [
          { ipBlock: { cidr: r.nodeCidr } },
          {
            namespaceSelector: { matchLabels: { "kubernetes.io/metadata.name": r.atelet.namespace } },
            podSelector: { matchLabels: r.atelet.labels },
          },
        ],
        ports: [{ protocol: "TCP", port: r.port }],
      }],
    },
  };
}

/** The JSON patch that points atelet's `--localhost-registry-replacement` at the in-cluster registry: replaces the flag's value, adds the flag when missing,
 * and is empty when it already holds. `changed` says whether to apply it. Throws when the DaemonSet has no such container.
 * @param {any} ds the atelet DaemonSet as JSON @param {any} [registryCfg] */
export function ateletRegistryPatch(ds, registryCfg = substrate.registry) {
  const a = registryCfg.atelet;
  const containers = ds?.spec?.template?.spec?.containers ?? [];
  const idx = containers.findIndex((c) => c.name === a.container);
  if (idx < 0) throw new Error(`DaemonSet ${a.daemonSet} has no container ${a.container}`);
  const want = `${a.flag}=${registryCfg.inCluster}`;
  const args = [...(containers[idx].args ?? [])];
  const at = args.findIndex((x) => x === a.flag || x.startsWith(a.flag + "="));
  if (at >= 0 && args[at] === want) return { changed: false, patch: [] };
  if (at >= 0) args[at] = want; else args.unshift(want);
  return { changed: true, patch: [{ op: "replace", path: `/spec/template/spec/containers/${idx}/args`, value: args }] };
}

/** What `substrate up` does, in order: the registry is applied before the pools that pull from it (a run's actor templates are made with the run, not here); the controller's
 * ServiceAccount, RBAC, ate access policy and the router's allow-list entry come last (the Job itself is applied by `submit`).
 * @param {any} [cfg]
 * @returns {string[]} */
export function upOrder(cfg = substrate) {
  return ["namespace", ...(cfg.registry ? ["registry", "atelet-registry"] : []), "worker-pools", "meter", ...(cfg.controllerJob ? ["controller"] : [])];
}

/** Whether the meter's image is still the all-zero placeholder in meter.cue (not built and pushed yet): `substrate up` leaves the meter out until it is. */
export function meterImagePending(rules = meterRules) {
  return /@sha256:0{64}$/.test(rules.deploy.image);
}

/** What `substrate up` does about a running VM (PRONTO-3676). The foreign-VM check guards the start of our own VM (its memory), not the run: when the VM is already
 * up, `up` only applies manifests, so a foreign VM must not block it. A foreign VM is refused only when `up` must start its own (`start`, with the one line `cmdUp` prints and exits 3 on).
 * @param {{ ownRunning?: string[], foreignRunning?: string[] }} vms what `listColimaVms` read
 * @param {string} profile our VM's profile (`substrateCfg.vm.profile`)
 * @returns {{ start: boolean, refuse?: string }} */
export function upVmVerdict({ ownRunning = [], foreignRunning = [] } = {}, profile) {
  if (ownRunning.includes(profile)) return { start: false };
  if (foreignRunning.length > 0) return { start: false, refuse: `foreign Colima VM running (${foreignRunning.join(", ")})` };
  return { start: true };
}

/**
 * The meter service's manifests (PRONTO-3361), applied by `substrate up`: a ServiceAccount (with TokenReview rights, for the state API), the
 * PVC holding the ledger, the Deployment (one replica, Recreate: two never hold the database; non-root, read-only root, no hostPath; the Claude Secret
 * mounted here and nowhere else), the Service (80 onto the relay, 8081 the state API) and the NetworkPolicy (the relay port only from the egress
 * gateway's pods, the state port only from the controller's pods). Facts are meter.cue's `deploy`. The image must be pinned by digest.
 */
export function meterManifests(rules = meterRules, imageOverride = null) {
  const d = rules.deploy;
  const image = String(imageOverride ?? d.image);
  if (!DIGEST_RE.test(image)) throw new Error(`meter image must be pinned by @sha256 digest: ${image}`);
  assertRegistryRef(image, substrate.registry, "meter image");
  const labels = { app: d.name };
  const meta = (name = d.name) => ({ name, namespace: d.namespace, labels });
  const claudeFile = `${d.claudeSecret.mountPath}/${d.claudeSecret.key}`;
  return [
    { apiVersion: "v1", kind: "ServiceAccount", metadata: meta(d.serviceAccount) },
    // The controller's identity for the state API: its projected token (audience `state.audience`) is what TokenReview admits.
    { apiVersion: "v1", kind: "ServiceAccount", metadata: meta(d.controllerServiceAccount) },
    {
      apiVersion: "rbac.authorization.k8s.io/v1",
      kind: "ClusterRoleBinding",
      metadata: { name: `${d.name}-auth-delegator`, labels },
      roleRef: { apiGroup: "rbac.authorization.k8s.io", kind: "ClusterRole", name: "system:auth-delegator" },
      subjects: [{ kind: "ServiceAccount", name: d.serviceAccount, namespace: d.namespace }],
    },
    {
      apiVersion: "v1",
      kind: "PersistentVolumeClaim",
      metadata: meta(d.stateVolume.claim),
      spec: { accessModes: ["ReadWriteOnce"], resources: { requests: { storage: d.stateVolume.size } } },
    },
    {
      apiVersion: "apps/v1",
      kind: "Deployment",
      metadata: meta(),
      spec: {
        replicas: d.replicas,
        strategy: { type: "Recreate" },
        selector: { matchLabels: labels },
        template: {
          metadata: { labels },
          spec: {
            serviceAccountName: d.serviceAccount,
            automountServiceAccountToken: true,
            securityContext: { runAsNonRoot: true, runAsUser: d.uid, runAsGroup: d.uid, fsGroup: d.uid, seccompProfile: { type: "RuntimeDefault" } },
            containers: [
              {
                name: "meter",
                image,
                ports: [{ name: "relay", containerPort: d.relayPort }, { name: "state", containerPort: d.statePort }],
                env: [
                  { name: "METER_RELAY_PORT", value: String(d.relayPort) },
                  { name: "METER_STATE_PORT", value: String(d.statePort) },
                  { name: "METER_DB", value: d.stateVolume.db },
                  { name: "METER_CLAUDE_TOKEN_FILE", value: claudeFile },
                  { name: "DENO_DIR", value: "/tmp/deno" },
                ],
                readinessProbe: { tcpSocket: { port: "relay" }, periodSeconds: 5 },
                livenessProbe: { tcpSocket: { port: "relay" }, periodSeconds: 20, failureThreshold: 6 },
                resources: d.resources,
                securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: ["ALL"] } },
                volumeMounts: [
                  { name: "state", mountPath: d.stateVolume.mountPath },
                  { name: "claude", mountPath: d.claudeSecret.mountPath, readOnly: true },
                  { name: "tmp", mountPath: "/tmp" },
                ],
              },
            ],
            volumes: [
              { name: "state", persistentVolumeClaim: { claimName: d.stateVolume.claim } },
              { name: "claude", secret: { secretName: d.claudeSecret.name, defaultMode: 0o440 } },
              { name: "tmp", emptyDir: {} },
            ],
          },
        },
      },
    },
    {
      apiVersion: "v1",
      kind: "Service",
      metadata: meta(),
      spec: {
        type: "ClusterIP",
        selector: labels,
        ports: [
          { name: "relay", port: rules.ports.relay, targetPort: "relay", protocol: "TCP" },
          { name: "state", port: rules.ports.state, targetPort: "state", protocol: "TCP" },
        ],
      },
    },
    {
      apiVersion: "networking.k8s.io/v1",
      kind: "NetworkPolicy",
      metadata: meta(),
      spec: {
        podSelector: { matchLabels: labels },
        policyTypes: ["Ingress"],
        ingress: [
          {
            from: [{ namespaceSelector: { matchLabels: { "kubernetes.io/metadata.name": d.relayFrom.namespace } }, podSelector: { matchLabels: d.relayFrom.podLabels } }],
            ports: [{ protocol: "TCP", port: d.relayPort }],
          },
          {
            from: [{ namespaceSelector: { matchLabels: { "kubernetes.io/metadata.name": d.namespace } }, podSelector: { matchLabels: d.stateFrom.podLabels } }],
            ports: [{ protocol: "TCP", port: d.statePort }],
          },
        ],
      },
    },
  ];
}

/** What seeds Actor 1's checkout with the unit suites' green-run records the actor image kept from its offline proof (PRONTO-3630, Dockerfile): the command for an app
 * name that is `[a-z0-9-]+` (seed-unit.sh does the rest and refuses a symlinked or escaping path), else `{refuse}` and nothing runs. */
export function seedUnitPlan(app) {
  if (typeof app !== "string" || !/^[a-z0-9-]+$/.test(app)) return { refuse: `app name ${JSON.stringify(app)} is not [a-z0-9-]+` };
  return { command: `/usr/local/lib/factory-actor/seed-unit.sh /work/repo ${app}` };
}

/** Why the actor image cannot gate a checkout, or null when it can (PRONTO-3562): the sayt version the image baked (`/usr/local/lib/factory-actor/sayt-version`, null when the
 * file is absent) against the one the checkout's `saytw` pins (`SAYT_VERSION="${SAYT_VERSION:-vX.Y.Z}"`, null when the target has no saytw). A mismatch would make the offline
 * verify actor's `./saytw generate` download sayt after Claude had spent; the controller refuses it first, with exit 3 and this one line. */
export function saytVersionRefusal({ image, saytw }) {
  if (saytw === null || saytw === undefined) return null;
  // The first assignment only: it is the pin; later lines (the launcher's own normalising of it) are not read.
  const m = /^SAYT_VERSION="\$\{SAYT_VERSION:-([^}"]+)\}"/m.exec(saytw);
  if (!m) return "the target's saytw has no SAYT_VERSION default to compare with the actor image's sayt; fix the launcher or this check (factory/substrate.js saytVersionRefusal)";
  if (m[1] === "latest") return "the target's saytw pins sayt `latest`, which is no pin: a run gates with whatever release is current, which the actor image cannot hold; pin a release in saytw";
  const want = m[1].startsWith("v") ? m[1] : `v${m[1]}`;
  const have0 = String(image ?? "").trim();
  const have = have0 === "" || have0.startsWith("v") ? have0 : `v${have0}`;
  if (have === "") return `the actor image has no sayt version record, but the target's saytw pins sayt ${want}; rebuild the actor image and pin its digest (factory/README.md, Actor image build)`;
  if (have !== want) return `the actor image carries sayt ${have} but the target's saytw pins sayt ${want}; rebuild the actor image and pin its digest (factory/README.md, Actor image build)`;
  return null;
}

/** Why the actor's PID 1 cannot reap, or null when it can (PRONTO-3627): the actor image's init is tini (its Dockerfile ENTRYPOINT); an image built before it runs Deno as PID 1, which
 * never reaps orphans, so a killed process stays a zombie that a liveness probe still sees and brawl-chess's slot suite fails `left: 1`. `comm` is the actor's `/proc/1/comm`
 * (null when unreadable). The controller refuses a run with it first, with exit 3 and this one line, before any spend. */
export function initRefusal(comm) {
  const have = String(comm ?? "").trim();
  if (have === "tini") return null;
  return `the actor's PID 1 is ${have === "" ? "unreadable" : `\`${have}\``}, not tini, so killed processes stay zombies and the target's slot suite fails; rebuild the actor image and pin its digest (factory/README.md, Actor image build)`;
}

/** Why the actor's cue-budget check refuses the run, or null when the wrapper will engage (PRONTO-3764): `output` is the preflight's fixed-format text — one
 * `marker <name>` line per container marker present (/.dockerenv, /run/.containerenv, KUBERNETES_SERVICE_HOST), then `wrapper present` or `wrapper missing`, then
 * the `cue` line (what `command -v cue` resolves to, reported only). A marker there makes machine/cue's container passthrough exec the real cue raw, outside the
 * memory pool; a missing wrapper at /home/dev/.local/share/pronto/cue-budget/cue leaves the budget nothing to wrap. The controller refuses with it first, exit 3,
 * before any spend. Unreadable output fails closed. */
export function cueBudgetRefusal(output) {
  const text = String(output ?? "");
  if (text.trim() === "") return "the actor's cue-budget check is unreadable, so the run's cue wrapper cannot be confirmed; rebuild the actor image and pin its digest (factory/README.md, Actor image build)";
  for (const m of text.matchAll(/^marker (\S+)$/gm)) {
    return `the actor carries the container marker \`${m[1]}\`, so machine/cue's container passthrough runs cue raw there and every evaluation escapes the memory budget; rebuild the actor image and pin its digest (factory/README.md, Actor image build)`;
  }
  if (/^wrapper missing$/m.test(text)) {
    return "the actor has no cue-budget wrapper at /home/dev/.local/share/pronto/cue-budget/cue, so cue runs raw outside the memory budget; rebuild the actor image and pin its digest (factory/README.md, Actor image build)";
  }
  if (!/^wrapper present$/m.test(text)) {
    return "the actor's cue-budget check is unreadable, so the run's cue wrapper cannot be confirmed; rebuild the actor image and pin its digest (factory/README.md, Actor image build)";
  }
  return null;
}

// --- `submit`'s board move (PRONTO-3639) ---

/** What `submit` allows the board move (`devflow start`) when Plane's shared breaker is open: at most `maxTries` runs and `maxWaitMs` of waiting in all, `slackMs` past the breaker's end. */
/** `submit`'s exit when the board move failed and it ended the Job: not one of the controller's own (3 refused, 5 cap, 6 failed, 7 timed out, 8 publish refused, 9 leak). */
export const BOARD_MOVE_EXIT = 10;

export const BOARD_MOVE = (() => {
  const b = substrate.controllerJob.boardMove;
  return { maxTries: b.maxTries, maxWaitMs: b.maxWaitS * 1000, slackMs: b.slackS * 1000, fallbackWaitMs: b.fallbackWaitS * 1000 };
})();

/** How `devflow start --claim` ended, from its result: `moved` (exit 0), `lost` (another session holds the issue: its message says the issue is no longer Ready, another pull took it, or it was pulled by another session), else `other`.
 * @param {{ ok: boolean, stdout?: string, stderr?: string }} r
 * @returns {"moved" | "lost" | "other"} */
export function boardMoveOutcome(r) {
  if (r.ok) return "moved";
  return /no longer Ready|another pull took it|pulled by another session/.test(`${r.stdout ?? ""}\n${r.stderr ?? ""}`) ? "lost" : "other";
}

/** The line the controller prints where it refuses admission for the attempt limit or the issue cap, which `submit` reads to label the issue (and nothing else: the prose of `admit refused:` is not parsed). */
export const REFUSED_MARKER = "PRONTO_FACTORY_REFUSED";

/** The marker line for a refusal: `PRONTO_FACTORY_REFUSED {"reason":"attempt-limit"|"issue-cap"|"other","text":"..."}`.
 * @param {"attempt-limit" | "issue-cap" | "other"} reason @param {string} text */
export function refusalLine(reason, text) {
  return `${REFUSED_MARKER} ${JSON.stringify({ reason, text: String(text) })}`;
}

/** What a log line says about a refusal: `{ reason, text }` when it is a marker line whose JSON parses and names one of the three reasons, else null (a line that does not parse is ignored).
 * @param {string} line
 * @returns {{ reason: "attempt-limit" | "issue-cap" | "other", text: string } | null} */
export function parseRefusal(line) {
  // Only the line's own start: a controller log line begins with the marker (or a `[pod]` prefix), so a marker an actor's text carries mid-line is not one.
  const m = /^(?:\[[^\]\s]*\]\s+)?PRONTO_FACTORY_REFUSED /.exec(String(line));
  if (!m) return null;
  let v;
  try { v = JSON.parse(String(line).slice(m[0].length)); } catch { return null; }
  if (v === null || typeof v !== "object" || !["attempt-limit", "issue-cap", "other"].includes(v.reason) || typeof v.text !== "string") return null;
  return { reason: v.reason, text: v.text };
}

/** Whether a controller log line says the run published a PR: its final JSON (pretty on success, one line on failure) carries `"pr": <number>` or `"published": true`.
 * Anchored to the line's own start (after an optional `[pod]` prefix and indentation): a line of progress text an actor's words reached never starts with the key.
 * @param {string} line */
export function publishedLine(line) {
  const t = String(line).replace(/^\[[^\]\s]*\]\s+/, "").trim();
  if (t.startsWith("{")) {
    try {
      const v = JSON.parse(t);
      return v !== null && typeof v === "object" && (typeof v.pr === "number" || v.published === true);
    } catch { return false; }
  }
  return /^"pr":\s*\d+/.test(t) || /^"published":\s*true/.test(t);
}

/** Whether the Backlog move may run after a run that ended non-zero: the board was moved by this submit (`boardState` "moved"), and the run published no PR (`prSeen` false: no log line said so).
 * @param {{ boardState: string | null, prSeen: boolean }} f */
export function backlogMoveAllowed(f) {
  return f.boardState === "moved" && !f.prSeen;
}

/** The controller's board gate (PRONTO-3642): what to do while `submit` has not yet said whether the issue's board move succeeded. `value` is the issue ConfigMap's `data.board`
 * (`moved`, `lost`, `failed`, or absent: null/""), `waitedS` the seconds already waited, `limitS` `controllerJob.boardWaitS`. `go` starts the actors; `end` closes the attempt with no Claude run
 * (the issue is not ours, or the move failed, or `submit` never answered); `wait` asks again.
 * @param {string | null | undefined} value @param {number} waitedS @param {number} limitS
 * @returns {{ action: "go" } | { action: "wait" } | { action: "end", reason: string }} */
export function boardGate(value, waitedS, limitS) {
  const v = String(value ?? "").trim();
  if (v === "moved") return { action: "go" };
  if (v === "lost") return { action: "end", reason: "the board move lost: another session holds the issue" };
  if (v === "failed") return { action: "end", reason: "the board move failed: the issue never reached Implementing" };
  if (waitedS >= limitS) return { action: "end", reason: `submit did not report the board move within ${limitS} s` };
  return { action: "wait" };
}

/**
 * What `submit` does when `devflow start` failed: `retry` after `waitMs` when Plane (not the issue) refused it, otherwise `end` the Job at once. Transient is what devflow's own
 * Plane client says is Plane's: its breaker line (`plane unavailable until`), no free request slot, and a 429, 502, 503, 504, timeout or lost connection (flow.js `tripsBreaker`), or a `devflow start` that itself timed out. Anything else
 * (an issue that cannot move, a missing key) is final. A retry waits the breaker's end (`downUntil`, the machine-wide file's value, null when absent), never past `maxWaitMs` in all
 * nor `maxTries` runs.
 * @param {{ stderr: string, downUntil?: number | null, now: number, waitedMs?: number, tries?: number }} f `tries` runs already made, `waitedMs` already waited
 * @param {typeof BOARD_MOVE} [limits]
 * @returns {{ action: "retry", waitMs: number, reason: string } | { action: "end", reason: string }}
 */
export function boardMoveVerdict(f, limits = BOARD_MOVE) {
  const text = String(f.stderr ?? "");
  const tries = f.tries ?? 0;
  const waited = f.waitedMs ?? 0;
  const m = /\bplane [A-Z]+ \S+: (\d{3}|timeout|network)\b/.exec(text);
  const failure = m ? (/^\d/.test(m[1]) ? Number(m[1]) : m[1]) : null;
  const breakerLine = /plane unavailable until/.test(text) || /no request slot free/.test(text) || /^command timed out$/.test(text.trim());
  const limited = failure !== null && (failure === 429 || failure === "network" || tripsBreaker(failure));
  if (!breakerLine && !limited) return { action: "end", reason: "the board refused the move" };
  if (tries >= limits.maxTries) return { action: "end", reason: `Plane was still unavailable after ${tries} tries` };
  const open = f.downUntil !== null && f.downUntil !== undefined && breakerOpen(f.downUntil, f.now);
  const waitMs = open ? f.downUntil - f.now + limits.slackMs : breakerLine ? limits.slackMs : limits.fallbackWaitMs;
  if (waited + waitMs > limits.maxWaitMs) return { action: "end", reason: `Plane's breaker stays open past the ${Math.round(limits.maxWaitMs / 1000)} s submit waits` };
  return { action: "retry", waitMs, reason: open ? "Plane's breaker is open" : "Plane refused the call" };
}
