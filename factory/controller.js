// The controller as a Kubernetes Job (PRONTO-3374), pure (zero I/O): the Job a `submit` applies, its ServiceAccount's RBAC, the caps ConfigMap, the ate access policy,
// the router's allow-list patch, transport selection, what a finished Job means as an exit code, and the router CONNECT protocol the in-cluster actor proxy speaks.
// Facts are substrate.cue `controllerJob`; nothing here names a namespace, port, path or image.
import { substrate, assertRegistryRef } from "./substrate.js";
import { meter as meterRules } from "./meter.js";
import { ghSecretManifest, parseGithubRemote } from "./publish.js";

/** The line the controller prints once it holds the issue's run lock: `submit` moves the board when it reads it. */
export const ADMITTED_MARKER = "factory: admitted";

const KEY_RE = /^[A-Z]+-\d+$/i;
const RUN_RE = new RegExp(meterRules.state.registration.runId);
const NAME_RE = /^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/;
export const ROLE_LABEL = "pronto.dev/factory-role";

/** Names of the environment variables the Job gives the controller (the values are paths under `controllerJob.mounts`, and the run's id). */
export const CONTROLLER_ENV = {
  incluster: "PRONTO_FACTORY_INCLUSTER",
  ghTokenFile: "PRONTO_FACTORY_GH_TOKEN_FILE",
  capsFile: "PRONTO_FACTORY_CAPS_FILE",
  meterTokenFile: "PRONTO_FACTORY_METER_TOKEN_FILE",
  ateTokenFile: "PRONTO_FACTORY_ATE_TOKEN_FILE",
  routerDir: "PRONTO_FACTORY_ROUTER_DIR",
  workDir: "PRONTO_FACTORY_WORK_DIR",
  runId: "PRONTO_FACTORY_RUN_ID",
  issueDir: "PRONTO_FACTORY_ISSUE_DIR",
};

/** Whether this process runs as the controller Job: the image's flag and a cluster API address (the ServiceAccount's own).
 * @param {(name: string) => string | undefined} get */
export function inClusterFrom(get) {
  return get(CONTROLLER_ENV.incluster) === "1" && !!get("KUBERNETES_SERVICE_HOST");
}

/** Which way commands reach the cluster: in the controller pod, the API server and the meter directly; on a Mac, a kubectl that sees the cluster (and has the
 * ate plugin), else the factory Colima VM's. `null` when none can.
 * @param {{ inCluster: boolean, hostOk?: boolean, vmOk?: boolean }} o
 * @returns {"incluster" | "host" | "colima" | null} */
export function selectTransport(o) {
  if (o.inCluster) return "incluster";
  if (o.hostOk) return "host";
  if (o.vmOk) return "colima";
  return null;
}

/** The ate CLI's arguments in the pod: `kubectl ate <verb>...` gains the API address and the projected token file (it rereads the file on every call).
 * Anything that is not an `ate` command is returned as it is.
 * @param {string[]} args @param {string} ateTokenFile @param {any} [cfg] */
export function inclusterArgs(args, ateTokenFile, cfg = substrate) {
  if (args[0] !== "ate") return args;
  const a = cfg.controllerJob.ate;
  return ["ate", `--endpoint=${a.endpoint}`, `--token-file=${ateTokenFile}`, ...args.slice(1)];
}

/** The controller Job of an issue: `<namePrefix>-<key lowercased>` (one name per issue: a second submit is refused by the API).
 * @param {string} key @param {any} [cfg] */
export function controllerJobName(key, cfg = substrate) {
  if (!KEY_RE.test(String(key))) throw new Error(`not an issue key: ${String(key)}`);
  return `${cfg.controllerJob.namePrefix}-${String(key).toLowerCase()}`;
}

/** Whether the controller image is still the all-zero placeholder in substrate.cue (not built and pushed yet).
 * @param {any} [cfg] */
export function controllerImagePending(cfg = substrate) {
  return /@sha256:0{64}$/.test(cfg.controllerJob.image);
}

/** The path of the file a mount holds.
 * @param {string} dir @param {string} file */
const at = (dir, file) => `${dir}/${file}`;

/**
 * The Job that runs `substrate run <KEY>` in the cluster: fixed name per issue, the `controller` role label (the meter's NetworkPolicy admits that to the state
 * port) and ServiceAccount, projected tokens for the state API and ate-api-server, a pod certificate for the router, the scoped GitHub token mounted read-only
 * from its Secret, the caps from their ConfigMap, emptyDir work dirs, no hostPath and no Claude Secret (the meter holds the Claude token), non-root with a
 * read-only root, resource limits, `backoffLimit` 0 (a failed run is never run again by the cluster: the run lock and the cap say whether a new one may start).
 * @param {string} key @param {string} runId @param {{ repoSlug: string, args?: string[], image?: string, cfg?: any, issueFiles?: boolean }} o
 */
export function controllerJobManifest(key, runId, o) {
  const cfg = o.cfg ?? substrate;
  const c = cfg.controllerJob;
  if (!RUN_RE.test(String(runId))) throw new Error(`invalid run id: ${String(runId)}`);
  const slug = parseGithubRemote(`https://github.com/${o.repoSlug}`);
  if (slug === null || slug !== o.repoSlug) throw new Error(`not a GitHub repo name (owner/name): ${String(o.repoSlug)}`);
  const [owner, repo] = slug.split("/");
  const image = String(o.image ?? c.image);
  assertRegistryRef(image, cfg.registry, "controller image");
  const name = controllerJobName(key, cfg);
  const ns = cfg.namespace;
  const KEY = String(key).toUpperCase();
  const m = c.mounts;
  const tokenKey = cfg.ghToken.key;
  const labels = { app: "factory-controller", [ROLE_LABEL]: c.role, "pronto.dev/factory-issue": KEY.toLowerCase() };
  const ro = (n, p) => ({ name: n, mountPath: p, readOnly: true });
  return {
    apiVersion: "batch/v1",
    kind: "Job",
    metadata: { name, namespace: ns, labels, annotations: { "pronto.dev/factory-run": runId, "pronto.dev/factory-issue": KEY } },
    spec: {
      ttlSecondsAfterFinished: c.ttlSecondsAfterFinished,
      backoffLimit: c.backoffLimit,
      activeDeadlineSeconds: c.activeDeadlineSeconds,
      template: {
        metadata: { labels },
        spec: {
          terminationGracePeriodSeconds: c.terminationGracePeriodSeconds,
          serviceAccountName: c.serviceAccount,
          automountServiceAccountToken: true,
          restartPolicy: "Never",
          securityContext: { runAsNonRoot: true, runAsUser: c.uid, runAsGroup: c.uid, fsGroup: c.uid, seccompProfile: { type: "RuntimeDefault" } },
          containers: [
            {
              name: "controller",
              image,
              imagePullPolicy: "IfNotPresent",
              args: ["run", KEY, "--repo-slug", slug, "--skip-devflow", ...(o.args ?? [])],
              env: [
                { name: CONTROLLER_ENV.incluster, value: "1" },
                { name: CONTROLLER_ENV.runId, value: runId },
                { name: CONTROLLER_ENV.ghTokenFile, value: at(m.githubToken, tokenKey) },
                { name: CONTROLLER_ENV.capsFile, value: at(m.caps, c.caps.key) },
                { name: CONTROLLER_ENV.meterTokenFile, value: at(m.meterToken, "token") },
                { name: CONTROLLER_ENV.ateTokenFile, value: at(m.ateToken, "token") },
                { name: CONTROLLER_ENV.routerDir, value: m.router },
                { name: CONTROLLER_ENV.workDir, value: m.work },
                ...(o.issueFiles ? [{ name: CONTROLLER_ENV.issueDir, value: m.issue }] : []),
                { name: "HOME", value: m.tmp },
                { name: "TMPDIR", value: m.tmp },
              ],
              resources: c.resources,
              securityContext: { allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: { drop: ["ALL"] } },
              volumeMounts: [
                ro("meter-token", m.meterToken),
                ro("ate-token", m.ateToken),
                ro("router", m.router),
                ro("github-token", m.githubToken),
                ro("caps", m.caps),
                ...(o.issueFiles ? [ro("issue", m.issue)] : []),
                { name: "work", mountPath: m.work },
                { name: "tmp", mountPath: m.tmp },
              ],
            },
          ],
          volumes: [
            { name: "meter-token", projected: { sources: [{ serviceAccountToken: { audience: meterRules.state.audience, expirationSeconds: cfg.controller.tokenTtlS, path: "token" } }] } },
            { name: "ate-token", projected: { sources: [{ serviceAccountToken: { audience: c.ate.audience, expirationSeconds: cfg.controller.tokenTtlS, path: "token" } }] } },
            {
              name: "router",
              projected: {
                sources: [
                  { podCertificate: { signerName: c.router.podSigner, keyType: c.router.keyType, credentialBundlePath: c.router.bundleFile } },
                  { clusterTrustBundle: { signerName: c.router.dnsSigner, labelSelector: { matchLabels: c.router.dnsLabel }, path: c.router.caFile } },
                ],
              },
            },
            { name: "github-token", secret: { secretName: ghSecretManifest(owner, repo).metadata.name, defaultMode: 0o440, items: [{ key: tokenKey, path: tokenKey }] } },
            { name: "caps", configMap: { name: c.caps.configMap, defaultMode: 0o444, items: [{ key: c.caps.key, path: c.caps.key }] } },
            ...(o.issueFiles ? [{ name: "issue", configMap: { name: issueConfigMapName(key, cfg), defaultMode: 0o444 } }] : []),
            { name: "work", emptyDir: { sizeLimit: c.workSizeLimit } },
            { name: "tmp", emptyDir: { sizeLimit: c.tmpSizeLimit } },
          ],
        },
      },
    },
  };
}

/** The controller's ServiceAccount, and one Role plus RoleBinding per entry of `controllerJob.rbac` (a namespace each): nothing cluster-wide.
 * @param {any} [cfg] */
export function controllerRbacManifests(cfg = substrate) {
  const c = cfg.controllerJob;
  const out = [{ apiVersion: "v1", kind: "ServiceAccount", metadata: { name: c.serviceAccount, namespace: cfg.namespace, labels: { app: "factory-controller" } } }];
  for (const [id, r] of Object.entries(c.rbac)) {
    const name = `${c.serviceAccount}-${id}`;
    const meta = { name, namespace: r.namespace, labels: { app: "factory-controller" } };
    out.push({ apiVersion: "rbac.authorization.k8s.io/v1", kind: "Role", metadata: meta, rules: r.rules });
    out.push({
      apiVersion: "rbac.authorization.k8s.io/v1",
      kind: "RoleBinding",
      metadata: meta,
      roleRef: { apiGroup: "rbac.authorization.k8s.io", kind: "Role", name },
      subjects: [{ kind: "ServiceAccount", name: c.serviceAccount, namespace: cfg.namespace }],
    });
  }
  return out;
}

/** The name of the ConfigMap that carries an issue's title and description into the pod (files, never arguments: a process list shows argv).
 * @param {string} key @param {any} [cfg] */
export function issueConfigMapName(key, cfg = substrate) {
  return `${controllerJobName(key, cfg)}-issue`;
}

/** The issue's ConfigMap, owned by the controller's Job (it goes when the Job does).
 * @param {string} key @param {string} title @param {string} description @param {{ name: string, uid: string }} owner the Job @param {any} [cfg] */
export function issueConfigMap(key, title, description, owner, cfg = substrate) {
  const f = cfg.controllerJob.issueFiles;
  return {
    apiVersion: "v1",
    kind: "ConfigMap",
    metadata: {
      name: issueConfigMapName(key, cfg),
      namespace: cfg.namespace,
      labels: { app: "factory-controller" },
      ownerReferences: [{ apiVersion: "batch/v1", kind: "Job", name: owner.name, uid: owner.uid }],
    },
    // `board` is always reset to "" (the controller's gate reads "" as not yet told), so a re-applied ConfigMap (the Job replace path) never keeps an earlier run's answer.
    data: { [f.titleKey]: String(title), [f.descriptionKey]: String(description), board: "" },
  };
}

/** The caps ConfigMap `submit` applies: the owner's unified factory config (public `config.cue` with `~/.config/pronto/factory.cue`), as the controller reads it.
 * @param {any} config @param {any} [cfg] */
export function capsConfigMap(config, cfg = substrate) {
  parseCapsConfig(JSON.stringify(config));
  const c = cfg.controllerJob;
  return { apiVersion: "v1", kind: "ConfigMap", metadata: { name: c.caps.configMap, namespace: cfg.namespace, labels: { app: "factory-controller" } }, data: { [c.caps.key]: JSON.stringify(config) } };
}

/** The unified factory config as the controller reads it from the mounted ConfigMap: refused when it holds no caps or no attempt limits (an empty file is not "no limits").
 * @param {string} text */
export function parseCapsConfig(text) {
  let cfg;
  try { cfg = JSON.parse(text); } catch { throw new Error("the caps file is not JSON"); }
  const caps = cfg?.caps;
  for (const k of ["attempt", "issue", "week"]) {
    if (typeof caps?.[k] !== "number" || !(caps[k] >= 0)) throw new Error(`the caps file has no caps.${k}`);
  }
  for (const k of ["maxImplementAttempts", "maxFixAttempts"]) {
    if (!Number.isInteger(cfg?.job?.[k]) || cfg.job[k] < 1) throw new Error(`the caps file has no job.${k}`);
  }
  // Absent in a caps file written before the ceiling existed: the default (config.cue's) applies.
  if (cfg.job.maxUnstartedAttempts === undefined) cfg.job.maxUnstartedAttempts = 10;
  else if (!Number.isInteger(cfg.job.maxUnstartedAttempts) || cfg.job.maxUnstartedAttempts < 1) throw new Error("the caps file has a bad job.maxUnstartedAttempts");
  return cfg;
}

/** The principal ate-api-server knows the controller's token as, and the SPIFFE ID of its pod certificate (the router's allow-list entry).
 * @param {any} [cfg] */
export function controllerIdentity(cfg = substrate) {
  const c = cfg.controllerJob;
  return {
    principal: `system:serviceaccount:${cfg.namespace}:${c.serviceAccount}`,
    spiffe: `spiffe://${c.router.trustDomain}/ns/${cfg.namespace}/sa/${c.serviceAccount}`,
  };
}

/** The atespace's access policy: the controller's ServiceAccount is an editor (create, delete and resume actors, templates and egress policies) and nothing more.
 * @param {any} [cfg] */
export function ateAccessPolicy(cfg = substrate) {
  return { metadata: { name: "default" }, bindings: [{ role: "editor", members: [`user:${controllerIdentity(cfg).principal}`] }] };
}

/** Whether `get access-policy`'s answer already is the policy: the controller is an editor, and nobody else's bindings are touched (they are kept by `merged`).
 * @param {any} current the policy as JSON, or null when the atespace has none @param {any} [cfg] */
export function accessPolicyPlan(current, cfg = substrate) {
  const want = ateAccessPolicy(cfg).bindings[0];
  if (!current) return { action: "create", policy: ateAccessPolicy(cfg) };
  const bindings = (current.bindings ?? []).map((b) => ({ ...b, members: [...(b.members ?? [])] }));
  const editor = bindings.find((b) => b.role === want.role);
  if (editor?.members.includes(want.members[0])) return { action: "keep", policy: current };
  if (editor) editor.members.push(want.members[0]); else bindings.push({ role: want.role, members: [...want.members] });
  return { action: "update", policy: { ...current, bindings } };
}

/** The JSON patch that adds the controller's SPIFFE ID to the router's `--ingress-allowed-spiffe-ids` (comma-separated; the other IDs stay), idempotent, or (`remove`) takes it out again.
 * The patch opens with a `test` of the args as they were read, so it fails (and changes nothing) when someone else edited the Deployment meanwhile. Throws when the Deployment has no
 * container with the flag (a router with none serves no traffic, and one is not invented here).
 * @param {any} dep the atenet-router Deployment as JSON @param {any} [cfg] @param {{ remove?: boolean }} [o] */
export function routerAllowPatch(dep, cfg = substrate, o = {}) {
  const flag = cfg.controllerJob.router.allowedFlag;
  const id = controllerIdentity(cfg).spiffe;
  const containers = dep?.spec?.template?.spec?.containers ?? [];
  for (let i = 0; i < containers.length; i++) {
    const was = [...(containers[i].args ?? [])];
    const args = [...was];
    const at = args.findIndex((a) => a.startsWith(`${flag}=`));
    if (at < 0) continue;
    const ids = args[at].slice(flag.length + 1).split(",").filter(Boolean);
    if (ids.includes(id) === !o.remove) return { changed: false, patch: [] };
    args[at] = `${flag}=${(o.remove ? ids.filter((x) => x !== id) : [...ids, id]).join(",")}`;
    const path = `/spec/template/spec/containers/${i}/args`;
    return { changed: true, patch: [{ op: "test", path, value: was }, { op: "replace", path, value: args }] };
  }
  throw new Error(`Deployment ${cfg.controllerJob.router.deployment} has no container with ${flag}`);
}

/** Whether the run's own timeouts fit the Job's deadline: `(implement + verify) + overhead + the grace period` must not pass `activeDeadlineSeconds`, or the cluster would end a run
 * that is within its limits. Flags not given take the defaults of `controllerJob.runBudget`. `null` when it fits, else why not.
 * @param {string[]} args the flags passed to the controller @param {any} [cfg] */
export function runBudgetProblem(args, cfg = substrate) {
  const c = cfg.controllerJob;
  const num = (name, dflt) => {
    const i = args.indexOf(name);
    return i >= 0 ? Number(args[i + 1]) : dflt;
  };
  // `--timeout-min` not given: the model's own default (a local model's `implementModel.local.<model>.timeoutMin`, PRONTO-3671), else the Job's.
  const mi = args.indexOf("--model");
  const model = mi >= 0 ? args[mi + 1] : cfg.implementModel?.default;
  const local = cfg.implementModel?.local;
  const own = typeof model === "string" && local && Object.hasOwn(local, model) ? local[model].timeoutMin : undefined;
  const implement = num("--timeout-min", own ?? c.runBudget.implementMin);
  const verify = Math.max(num("--verify-timeout-min", 0), c.runBudget.verifyMin);
  if (!(implement > 0) || !(verify > 0)) return "the timeouts are not positive numbers";
  const cap = cfg.actorDefaults?.maxProcessMin;
  if (cap !== undefined && (implement > cap || verify > cap)) return `--timeout-min ${implement} and --verify-timeout-min ${verify} may not pass ${cap} min (actorDefaults.maxProcessMin), the longest one process the actor runs`;
  const b = c.runBudget;
  const need = (b.setupMin + implement + 1 + b.postMin + verify + b.publishMin) * 60 + b.overheadS + c.terminationGracePeriodSeconds;
  return need <= c.activeDeadlineSeconds ? null : `--timeout-min ${implement} and the verify budget ${verify} min need ${need} s with setup, post, publish and teardown, past the Job's ${c.activeDeadlineSeconds} s deadline`;
}

const VALUE_FLAGS = ["--cap", "--title", "--description", "--model", "--timeout-min", "--verify-timeout-min", "--max-wait-min"];
const BOOL_FLAGS = ["--dry-admit", "--dry-lock", "--no-publish", "--no-brawl-chess", "--allow-empty-diff"];
const REPEAT_FLAGS = ["--target"];
const REFUSED_FLAGS = {
  "--from-head": "a run from the working tree's HEAD cannot be submitted: the controller clones the repo from GitHub",
  "--ledger-db": "the meter is the ledger in the cluster",
  "--db": "the meter is the ledger in the cluster",
  "--projects-dir": "the meter keeps the transcripts in the cluster",
  "--projects": "the meter keeps the transcripts in the cluster",
  "--skip-devflow": "the controller never reaches the board (submit moves the issue itself)",
};

/** `submit`'s arguments after the key: the ones the controller takes (passed on as they are), `--repo <path>` (where the issue's board and the origin remote are read) and
 * `--repo-slug <owner/name>`; the flags that only mean something on a Mac are refused by name.
 * @param {string[]} args */
export function parseSubmitFlags(args) {
  /** @type {string[]} */
  const pass = [];
  /** @type {{ pass: string[], repo: string | null, repoSlug: string | null, title: string | null, description: string | null, dryAdmit: boolean, dryLock: boolean, errors: string[] }} */
  const out = { pass, repo: null, repoSlug: null, title: null, description: null, dryAdmit: false, dryLock: false, errors: [] };
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (a in REFUSED_FLAGS) { out.errors.push(`${a}: ${REFUSED_FLAGS[a]}`); continue; }
    if (BOOL_FLAGS.includes(a)) { pass.push(a); if (a === "--dry-admit") out.dryAdmit = true; if (a === "--dry-lock") out.dryLock = true; continue; }
    if (VALUE_FLAGS.includes(a) || REPEAT_FLAGS.includes(a) || a === "--repo" || a === "--repo-slug") {
      const v = args[i + 1];
      if (v === undefined || v.startsWith("--")) { out.errors.push(`${a} needs a value`); continue; }
      i++;
      if (a === "--repo") out.repo = v;
      else if (a === "--repo-slug") out.repoSlug = v;
      else {
        // The issue's words go in a file (`issueConfigMap`), not in the Job's arguments.
        if (a === "--title") out.title = v;
        else if (a === "--description") out.description = v;
        else pass.push(a, v);
      }
      continue;
    }
    out.errors.push(`unknown argument ${a}`);
  }
  if (out.dryLock && !out.dryAdmit) out.errors.push("--dry-lock needs --dry-admit: alone it would start a real, paid run");
  return out;
}

/** What `submit` does with a Job of the same name that exists already: refuse while it runs (a second controller for the issue), replace it once it finished (its logs
 * and name were being kept for `ttlSecondsAfterFinished`), or create again when it vanished meanwhile.
 * @param {any} job the Job as JSON, or null when it is gone */
export function submitStep(job) {
  if (!job) return { action: "create", reason: null };
  const done = (job.status?.conditions ?? []).some((c) => (c.type === "Complete" || c.type === "Failed") && c.status === "True");
  if (done) return { action: "replace", reason: null };
  return { action: "refuse", reason: `${job.metadata?.name} is still running (run ${job.metadata?.annotations?.["pronto.dev/factory-run"] ?? "unknown"}): one controller per issue` };
}

/**
 * What a Job's end means as `submit`'s exit code: `{ done: false }` while it runs; 0 when it succeeded; otherwise the controller's own exit code (3 admit refused, 5 cap,
 * 6 failed, 7 timed out, 8 publish refused, 9 leak) from its terminated container, and the config's codes when the cluster ended the pod (out of memory, the Job's deadline, an eviction).
 * @param {any} job the Job as JSON @param {any} pods the Job's pods as a list @param {any} [cfg]
 */
export function jobOutcome(job, pods, cfg = substrate) {
  const x = cfg.controllerJob.exits;
  // A Job that is gone (deleted by `cancel`, by submit's own end, or by its ttl) will never finish: `submit` made it, so a missing one is an end, not a Job still to start.
  if (!job) return { done: true, code: x.other, reason: "the Job is gone (deleted)" };
  const conds = job?.status?.conditions ?? [];
  if ((job?.status?.succeeded ?? 0) >= 1 || conds.some((c) => c.type === "Complete" && c.status === "True")) return { done: true, code: 0, reason: null };
  const failed = conds.find((c) => c.type === "Failed" && c.status === "True");
  if (!failed) return { done: false, code: null, reason: null };
  const items = [...(pods?.items ?? [])].sort((a, b) => String(a.metadata?.creationTimestamp).localeCompare(String(b.metadata?.creationTimestamp)));
  const pod = items.at(-1);
  const t = pod?.status?.containerStatuses?.find((s) => s.name === "controller")?.state?.terminated;
  if (t?.reason === "OOMKilled") return { done: true, code: x.oomKilled, reason: "the controller ran out of memory (OOMKilled)" };
  if (failed.reason === "DeadlineExceeded") return { done: true, code: x.deadlineExceeded, reason: "the Job passed its active deadline" };
  if (t && Number.isInteger(t.exitCode) && t.exitCode > 0) return { done: true, code: Math.min(t.exitCode, 255), reason: t.message || t.reason || null };
  return { done: true, code: x.other, reason: pod?.status?.reason ? `${pod.status.reason}: ${pod.status.message ?? ""}`.trim() : (failed.message ?? failed.reason ?? "the pod ended without an exit code") };
}

// --- The router's CONNECT protocol (what `kubectl ate proxy actor` speaks, with the pod's own certificate) ---

/** The request that opens a tunnel to an actor's port through atenet-router's CONNECT listener. Names are validated: they end up in a header.
 * @param {string} atespace @param {string} actor @param {number} port */
export function connectRequest(atespace, actor, port) {
  if (!NAME_RE.test(atespace) || !NAME_RE.test(actor)) throw new Error("not an atespace or actor name");
  if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("not a port");
  return `CONNECT ${actor}:${port} HTTP/1.1\r\nHost: ${actor}:${port}\r\nate-target-actor: ${atespace}/${actor}\r\n\r\n`;
}

/** The router's answer to a CONNECT, from the bytes read so far: `complete` once the header ends, with its status, the header's length (the rest are the actor's bytes) and,
 * for a refusal, the message.
 * @param {Uint8Array} bytes */
export function parseConnectResponse(bytes) {
  const text = new TextDecoder("latin1").decode(bytes);
  const end = text.indexOf("\r\n\r\n");
  if (end < 0) return { complete: false, status: null, headerLength: 0, message: null };
  const m = /^HTTP\/1\.[01] (\d{3})/.exec(text);
  const status = m ? Number(m[1]) : null;
  return { complete: true, status, ok: status !== null && status >= 200 && status < 300, headerLength: end + 4, message: status !== null && !(status >= 200 && status < 300) ? text.slice(end + 4).trim().slice(0, 500) || text.slice(0, end).split("\r\n")[0] : null };
}

/** A pod certificate's credential bundle (the private key followed by the certificate chain, PEM) as its two halves, for a TLS client.
 * @param {string} pem */
export function splitCredentialBundle(pem) {
  const blocks = [...String(pem).matchAll(/-----BEGIN ([A-Z ]+)-----[\s\S]*?-----END \1-----/g)].map((b) => ({ type: b[1], text: b[0] }));
  const key = blocks.find((b) => b.type.endsWith("PRIVATE KEY"));
  const chain = blocks.filter((b) => b.type === "CERTIFICATE");
  if (!key || chain.length === 0) throw new Error("the credential bundle has no private key and certificate chain");
  return { key: `${key.text}\n`, chain: `${chain.map((b) => b.text).join("\n")}\n` };
}

/** Where the controller finds the meter's state API: its Service by name, on the state port (never a port-forward in the pod).
 * @param {any} [cfg] */
export function inclusterMeterUrl(cfg = substrate) {
  const d = meterRules.deploy;
  return `http://${d.name}.${d.namespace}.${cfg.controllerJob.router.clusterDomain}:${meterRules.ports.state}`;
}
