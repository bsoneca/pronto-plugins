// Pure multi-node Agent Substrate (ate.dev) planning, manifest generation,
// isolation verification, and workflow evaluation logic (zero I/O).
import configJson from "./config.json" with { type: "json" };
import substrateJson from "./substrate.json" with { type: "json" };
import { meter as meterRules, validateRegistration } from "./meter.js";

export const config = configJson;
export const substrate = substrateJson;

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

/** Generates a protojson-compliant ActorTemplate manifest with headroom, trustBundle, and golden snapshot checks.
 * @param {any} actorCfg
 * @param {any} [substrateCfg]
 * @param {string | null} [imageOverride]
 * @param {any} [poolCfg]
 */
export function actorTemplateManifest(actorCfg, substrateCfg = substrate, imageOverride = null, poolCfg = null) {
  if (!actorCfg || typeof actorCfg !== "object") {
    throw new Error("actorCfg is required");
  }
  const image = String(imageOverride ?? substrateCfg.actorImage ?? "").trim();
  if (!DIGEST_RE.test(image)) {
    throw new Error(`actorTemplate ${actorCfg.templateName}: container image must be pinned by @sha256 digest: ${image}`);
  }
  assertRegistryRef(image, substrateCfg.registry, `actorTemplate ${actorCfg.templateName}`);
  const defaults = substrateCfg.actorDefaults;
  if (defaults.goldenSnapshotMode !== "GOLDEN_SNAPSHOT_MODE_DISABLED") {
    throw new Error(`actorTemplate ${actorCfg.templateName}: goldenSnapshotConfig.mode must be GOLDEN_SNAPSHOT_MODE_DISABLED`);
  }
  const tb = substrateCfg.trustBundle;
  if (!tb || !Array.isArray(tb.names) || !tb.names.includes("egress-mitm.ate.dev")) {
    throw new Error(`actorTemplate ${actorCfg.templateName}: trustBundle must include egress-mitm.ate.dev`);
  }
  const resolvedPool = poolCfg ?? Object.values(substrateCfg.workerPools ?? {}).find((p) => p.slot === actorCfg.workerSlot);
  if (!resolvedPool) {
    throw new Error(`actorTemplate ${actorCfg.templateName}: no worker pool for slot ${actorCfg.workerSlot}`);
  }
  const poolLimitMiB = resolvedPool.poolMemoryLimitsMiB;
  const maxActorMemBytes = (poolLimitMiB - 64) * 1024 * 1024;
  if (defaults.actorMemoryBytes > maxActorMemBytes) {
    throw new Error(
      `actorTemplate ${actorCfg.templateName}: memoryBytes ${defaults.actorMemoryBytes} exceeds headroom ceiling ${maxActorMemBytes}`,
    );
  }
  const direct = substrateCfg.isolation?.directHost;
  const env = [...(defaults.env ?? []), ...(actorCfg.env ?? [])].map((e) => {
    const val = String(e.value ?? "");
    if (direct && val.includes(direct)) {
      throw new Error(`actorTemplate ${actorCfg.templateName}: env ${e.name} names the model API ${direct}: actors reach Claude only through the meter`);
    }
    if (TOKEN_RE.test(val)) {
      throw new Error(`actorTemplate ${actorCfg.templateName}: refused real Anthropic token in env ${e.name}`);
    }
    if (e.name === "CLAUDE_CODE_OAUTH_TOKEN" && val !== defaults.placeholderToken) {
      throw new Error(`actorTemplate ${actorCfg.templateName}: CLAUDE_CODE_OAUTH_TOKEN must be placeholder-do-not-use`);
    }
    return { name: e.name, value: val };
  });
  return {
    metadata: {
      atespace: substrateCfg.atespace,
      name: actorCfg.templateName,
    },
    workerSelector: {
      matchLabels: { ...(actorCfg.workerSelector ?? {}) },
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

/** The run ids whose key Secret is stale: older than the sweep's grace, and no live actor carries the run's short id.
 * @param {{ name: string, createdAt: string }[]} secrets the run-key namespace's Secrets
 * @param {string[]} actorNames the atespace's live actors
 * @param {number} nowMs
 * @param {any} [cfg] substrate (runKeys, controller) */
export function staleRunKeys(secrets, actorNames, nowMs, cfg = substrate) {
  const prefix = `${cfg.runKeys.secretPrefix}-`;
  const out = [];
  for (const sec of secrets ?? []) {
    if (typeof sec?.name !== "string" || !sec.name.startsWith(prefix)) continue;
    const runId = sec.name.slice(prefix.length);
    if (!new RegExp(meterRules.state.registration.runId).test(runId)) continue;
    const created = Date.parse(sec.createdAt);
    if (!Number.isFinite(created) || nowMs - created < cfg.controller.sweepGraceMs) continue;
    const short = runShortId(runId);
    if ((actorNames ?? []).some((a) => String(a).endsWith(`-${short}`))) continue;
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

/** The body of `POST /v1/runs`, checked by the meter's own rule before it is sent.
 * @param {{ runId: string, issue: string, key: string, caps: { attempt: number, issue: number, week: number } }} run */
export function meterRegistration(run) {
  const body = { runId: run.runId, issue: run.issue, key: run.key, caps: run.caps };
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

/** Plans two-node placement assigning Actor 1 (implement) and Actor 2 (verify) to distinct Ready worker nodes. */
export function planMultiNodeActors(nodesStatus, pools = substrate.workerPools, actors = substrate.actors) {
  const readySet = new Set(nodesStatus?.readyWorkerNames ?? []);
  if (readySet.size < 2) {
    return {
      valid: false,
      reason: `need at least 2 Ready worker nodes, found ${readySet.size}`,
      implement: null,
      verify: null,
    };
  }
  const poolList = [pools.a, pools.b];
  const readyPools = poolList.filter((p) => readySet.has(p.nodeName));
  if (readyPools.length < 2) {
    return {
      valid: false,
      reason: `configured workerPool nodes not Ready (${poolList.map((p) => p.nodeName).join(", ")})`,
      implement: null,
      verify: null,
    };
  }
  if (pools.a.nodeName === pools.b.nodeName || pools.a.slot === pools.b.slot) {
    return {
      valid: false,
      reason: "workerPools must target distinct nodes and slots",
      implement: null,
      verify: null,
    };
  }
  const implPool = poolList.find((p) => p.slot === actors.implement.workerSlot);
  const verPool = poolList.find((p) => p.slot === actors.verify.workerSlot);
  if (!implPool || !verPool || implPool.nodeName === verPool.nodeName) {
    return {
      valid: false,
      reason: "implement and verify actors must resolve to distinct worker pools/nodes",
      implement: null,
      verify: null,
    };
  }
  return {
    valid: true,
    reason: null,
    implement: {
      templateName: actors.implement.templateName,
      poolName: implPool.name,
      nodeName: implPool.nodeName,
      slot: implPool.slot,
      injectCredential: true,
    },
    verify: {
      templateName: actors.verify.templateName,
      poolName: verPool.name,
      nodeName: verPool.nodeName,
      slot: verPool.slot,
      injectCredential: false,
    },
  };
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
 * a target's optional `timeoutSec`, default 600, and `env`, names `^[A-Z_][A-Z0-9_]*$` and values with no token in them).
 * @param {string} repoKind
 * @param {{ includeBrawlChess?: boolean, targets?: string[], targetConfig?: { admittedTargets?: Array<{ path: string, admitted?: boolean, fromRoot?: boolean, verbs?: string[], timeoutSec?: number, env?: Record<string, string> }> } }} [opts]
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
      for (const v of Array.isArray(t.verbs) ? t.verbs : []) {
        // The same placement rule as pronto's tools/factory/target.js buildTargetGateCommands.
        const cmd = t.fromRoot || v.startsWith("(") || v.includes(t.path) ? v : `(cd ${t.path} && ${v})`;
        cmds.push(cmd);
        steps.push({ cmd, timeoutMs: timeoutSec * 1000, env: { ...env } });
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
      reason: String(s?.reason ?? s?.stderr ?? "failed"),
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

/** Environment names child processes may inherit: enough for git (ssh, proxies, CA bundle), gitleaks, kubectl and colima, never tokens. */
export const CHILD_ENV_ALLOW = [
  "PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR", "TERM",
  "CUE", "CUE_CACHE", "CUE_CACHE_DIR", "CUE_MEM_GB", "COLIMA_HOME", "LIMA_HOME", "KUBECONFIG", "XDG_CONFIG_HOME", "XDG_CACHE_HOME",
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

/** Maps of an ActorTemplate the manifest owns whole: a key only the existing one holds there is a change. */
const OWNED_MAPS = ["workerSelector.matchLabels"];

/** The first path at which an existing ActorTemplate differs from the desired manifest, or null when it carries
 * everything the manifest sets. Fields only the server adds (status, uid, resourceVersion, defaults) are ignored,
 * except inside an owned map (workerSelector.matchLabels), where a non-empty extra key counts. A number and its
 * decimal string are equal (protojson prints int64 as a string), and an empty value the server leaves out equals
 * one the manifest holds. Arrays compare in order.
 * @param {any} desired
 * @param {any} existing
 * @returns {string | null}
 */
export function actorTemplateDiff(desired, existing) {
  const empty = (v) =>
    v === undefined || v === null || v === "" ||
    (Array.isArray(v) && v.length === 0) ||
    (typeof v === "object" && !Array.isArray(v) && Object.keys(v).length === 0);
  /** @returns {string | null} */
  const walk = (d, e, path) => {
    if (empty(d)) return empty(e) ? null : path;
    if (Array.isArray(d)) {
      if (!Array.isArray(e) || d.length !== e.length) return path;
      for (let i = 0; i < d.length; i++) {
        const r = walk(d[i], e[i], `${path}[${i}]`);
        if (r !== null) return r;
      }
      return null;
    }
    if (typeof d === "object") {
      if (typeof e !== "object" || e === null || Array.isArray(e)) return path;
      for (const k of Object.keys(d)) {
        const r = walk(d[k], e[k], path ? `${path}.${k}` : k);
        if (r !== null) return r;
      }
      if (OWNED_MAPS.includes(path)) {
        for (const k of Object.keys(e)) {
          if (!(k in d) && !empty(e[k])) return `${path}.${k}`;
        }
      }
      return null;
    }
    return String(d) === String(e) ? null : path;
  };
  return walk(desired, existing, "");
}

/** Refuses to delete an ActorTemplate while any actor lives in the atespace: names the template, the actors and
 * the differing field. `actorsJson` is the parsed `ate get actors -o json` (a list, or an object holding one).
 * @param {string} templateName
 * @param {string} diffPath
 * @param {any} actorsJson
 * @returns {null}
 */
export function assertNoLiveActors(templateName, diffPath, actorsJson) {
  // `ate get actors -o json` prints `{}` for none (protojson drops an empty list). Any other shape it is not known to print
  // is refused, never read as "no actors": the check fails closed.
  let list;
  if (Array.isArray(actorsJson)) list = actorsJson;
  else if (actorsJson && typeof actorsJson === "object" && Object.keys(actorsJson).length === 0) list = [];
  else if (Array.isArray(actorsJson?.actors)) list = actorsJson.actors;
  else if (Array.isArray(actorsJson?.items)) list = actorsJson.items;
  else throw new Error(`actor-template ${templateName} differs at ${diffPath}, and the actor list has an unknown shape: not recreating it`);
  if (list.length === 0) return null;
  const names = list.map((a) => a?.metadata?.name ?? a?.name ?? "?");
  throw new Error(
    `actor-template ${templateName} differs at ${diffPath} but actors are live (${names.join(", ")}): not recreating it`,
  );
}

/** Minutes a run's setup (actor create, repo copy, image check) may take before Claude starts, and the post-processing budget after it. */
export const SETUP_BUDGET_MIN = 15;
export const POST_BUDGET_MIN = 15;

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

/** What `substrate up` does, in order: the registry is applied before the pools and actor templates that pull from it.
 * @param {any} [cfg]
 * @returns {string[]} */
export function upOrder(cfg = substrate) {
  return ["namespace", ...(cfg.registry ? ["registry", "atelet-registry"] : []), "worker-pools", "actor-templates", "meter"];
}

/** Whether the meter's image is still the all-zero placeholder in meter.cue (not built and pushed yet): `substrate up` leaves the meter out until it is. */
export function meterImagePending(rules = meterRules) {
  return /@sha256:0{64}$/.test(rules.deploy.image);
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
