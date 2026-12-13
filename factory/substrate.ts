// Multi-node Agent Substrate (ate.dev) CLI & orchestrator for pronto-factory.
// Subcommands: status | up | provision-secret | provision-gh-secret | run <KEY> | submit <KEY> | cancel <KEY> | verify-isolation | registry-gc [--dry-run]
// Pure planning, manifest generation, and verdicts live in factory/substrate.js.
import { dirname, join } from "node:path";
import { boardOf, devflowOf } from "../devflow/spec.ts";
import { callsDir, downUntil } from "../devflow/plane.ts";
import { dayOf } from "./ledger.js";
import { meter as meterRules } from "./meter.js";
import { attemptsForKey, importAll, open, recordAttempt, sessionListUsd, spendForCaps, walk } from "./ledger.ts";
import { StateClient } from "./state.ts";
import { startRouterProxy } from "./actorproxy.ts";
import { sourceHash } from "./imagehash.ts";
import {
  ADMITTED_MARKER,
  accessPolicyPlan,
  capsConfigMap,
  CONTROLLER_ENV,
  controllerImagePending,
  controllerJobManifest,
  controllerJobName,
  controllerRbacManifests,
  inClusterFrom,
  inclusterArgs,
  inclusterMeterUrl,
  issueConfigMap,
  issueConfigMapName,
  jobOutcome,
  parseCapsConfig,
  parseSubmitFlags,
  routerAllowPatch,
  runBudgetProblem,
  selectTransport,
  submitStep,
} from "./controller.js";
import type { MoveFields } from "./state.ts";
import {
  buildBrief,
  checkAdmission,
  branchName,
  checkAttemptLimit,
  checkPublish,
  effectiveCap,
  gitleaksConfigWithFactoryRules,
  lastPushedHead,
  checkClaudeTokenExpiry,
  parseClaudeResult,
  redactSecrets,
  shouldEvict,
  textContainsSecret,
  validateTranscriptEntry,
} from "./run.js";
import {
  actorTemplateManifest,
  actorTemplateName,
  actorGoneVerdict,
  admitByCapacity,
  actorList,
  actorName,
  actorPlacementProblem,
  parseMemoryOutput,
  pollErrorVerdict,
  safeLogText,
  safeProcessName,
  safeToolName,
  workerPodJson,
  meterCostUsd,
  SNAPSHOT_TRANSCRIPT_CAP,
  snapshotTranscriptPlan,
  clusterConfigDrift,
  resumeStep,
  parseActorTemplateName,
  staleRunTemplates,
  templateDeleteSucceeded,
  activeRunIdsOf,
  buildProntoWorkflowCommands,
  capTranscriptEntries,
  classifyHttpsResult,
  denyAllEgressPolicyManifest,
  egressPolicyManifest,
  TRANSCRIPT_CAP,
  evaluateChangedFiles,
  evaluateIsolationProbes,
  childEnvFrom,
  classifyTcpReply,
  classifyUdpResult,
  implementClaudeCommand,
  implementLocalOf,
  localLeaseVerdict,
  localFailuresBefore,
  defaultTimeoutMin,
  qwen4BinDir,
  leaseDirOk,
  withLease,
  secretDeleteSucceeded,
  evaluateWorkflowRun,
  shapeStepOutput,
  shapeKeptWork,
  capReason,
  blockedProbeSpecs,
  exitWithMeter,
  meterCaps,
  meterFigures,
  meterPoll,
  meterImagePending,
  meterManifests,
  meterRegistration,
  meterStopReason,
  newRunKey,
  runShortId,
  staleRunKeys,
  resolveImplementModel,
  saytVersionRefusal,
  seedUnitPlan,
  initRefusal,
  cueBudgetRefusal,
  namespacePolicyConfigMap,
  parseNodeStatuses,
  planMultiNodeActors,
  POST_BUDGET_MIN,
  registryManifests,
  runKeySecretCreateArgs,
  runKeySecretDeleteArgs,
  runKeySecretGetArgs,
  ateletRegistryPatch,
  upOrder,
  upVmVerdict,
  SETUP_BUDGET_MIN,
  substrate as substrateCfg,
  tokenMarginMs,
  workerPoolManifest,
  BOARD_MOVE_EXIT,
  boardGate,
  boardMoveOutcome,
  boardMoveVerdict,
  backlogMoveAllowed,
  parseRefusal,
  publishedLine,
  refusalLine,
} from "./substrate.js";
import { ghKeychainService, annotationClearTolerated, credentialArgs, ghSecretManifest, gitEnvFrom, parseGithubRemote, secretAnnotationClearArgs, secretApplyArgs, verifyDeadlineMin } from "./publish.js";
import { checkTokenCapabilities, readScopedToken } from "./ghtoken.ts";
import { publishVerified } from "./publish.ts";
import { listColimaVms, readMacMemory, vmUp } from "./vm.ts";
import { createHash } from "node:crypto";
import { brokenItemsOf, brokenOf, diskAdmission, imageRefsIn, INVENTORY_SCRIPT, keepVerdict, lockVerdict, parseFreeGiB, parseInventory, pinsOf, readOutcome, registryPlan, revisionPaths, unreadableOf, verifyPlan, verifyVerdict } from "./registry.js";

/** How commands reach the cluster: from a Mac, a kubectl that sees it (`host`) or the factory VM's (`colima`); in the controller Job (PRONTO-3374), the API server, ate-api-server
 * and the meter directly (`incluster`: no colima ssh, no port-forward, no Keychain, no host path). Chosen once by `selectTransport`. */
type Transport = "host" | "colima" | "incluster";

/** Whether this process is the controller Job. */
const IN_CLUSTER = inClusterFrom((n) => Deno.env.get(n));

/** The controller Job's projected tokens and mounts (named by its env, `controllerJobManifest`). */
const ateTokenFile = (): string => Deno.env.get(CONTROLLER_ENV.ateTokenFile) ?? "";
const meterTokenFile = (): string => Deno.env.get(CONTROLLER_ENV.meterTokenFile) ?? "";

const HOME = Deno.env.get("HOME") ?? "";
const CACHE_ROOT = join(Deno.env.get("XDG_CACHE_HOME") ?? join(HOME, ".cache"), "pronto", "factory");
const DEFAULT_DB = join(CACHE_ROOT, "ledger.sqlite");
const DEFAULT_PROJECTS = join(HOME, ".claude", "projects");
const USER_CONFIG_CUE = Deno.env.get("PRONTO_FACTORY_CONFIG") ?? join(HOME, ".config", "pronto", "factory.cue");
const COLIMA_HOME = Deno.env.get("COLIMA_HOME") ?? join(HOME, ".colima");
const REPO_ROOT = decodeURIComponent(new URL("../", import.meta.url).pathname).replace(/\/+$/, "");

/** Why a phase was stopped (deadline, eviction, signal): the only error the catch reports as a timeout (exit 7); any other error is the real one. */
class PhaseAbort extends Error {
  override name = "PhaseAbort";
}

function flag(args: string[], name: string): string | null {
  const i = args.indexOf(name);
  return i >= 0 && i + 1 < args.length && !args[i + 1].startsWith("--") ? args[i + 1] : null;
}

function flags(args: string[], name: string): string[] {
  return args.flatMap((a, i) => (a === name && i + 1 < args.length && !args[i + 1].startsWith("--") ? [args[i + 1]] : []));
}

function shellQuote(s: string): string {
  return `'${s.replaceAll("'", `'\\''`)}'`;
}

function childEnv(extra: Record<string, string> = {}): Record<string, string> {
  return childEnvFrom((name) => Deno.env.get(name), extra);
}

async function runCmd(
  cmd: string,
  args: string[],
  opts: { cwd?: string; env?: Record<string, string>; inheritEnv?: boolean; stdinText?: string; timeoutMs?: number } = {},
) {
  const child = new Deno.Command(cmd, {
    args,
    cwd: opts.cwd,
    ...(opts.inheritEnv ? { env: opts.env } : { clearEnv: true, env: childEnv(opts.env) }),
    stdin: opts.stdinText !== undefined ? "piped" : "null",
    stdout: "piped",
    stderr: "piped",
  }).spawn();

  if (opts.stdinText !== undefined) {
    const w = child.stdin.getWriter();
    await w.write(new TextEncoder().encode(opts.stdinText));
    await w.close();
  }

  const outPromise = child.output();
  if (!opts.timeoutMs) {
    const out = await outPromise;
    const dec = new TextDecoder();
    return {
      ok: out.success,
      code: out.code,
      timedOut: false,
      stdout: dec.decode(out.stdout),
      stderr: dec.decode(out.stderr),
    };
  }

  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeoutPromise = new Promise<{ timedOut: true }>((resolve) => {
    timer = setTimeout(() => {
      try { child.kill("SIGKILL"); } catch { /* already dead */ }
      child.stdout.cancel().catch(() => {});
      child.stderr.cancel().catch(() => {});
      resolve({ timedOut: true });
    }, opts.timeoutMs);
  });

  const res = await Promise.race([
    outPromise.then((out) => ({ timedOut: false as const, out })),
    timeoutPromise,
  ]);
  clearTimeout(timer);
  if (res.timedOut) {
    outPromise.catch(() => {});
    return { ok: false, code: 124, timedOut: true, stdout: "", stderr: "command timed out" };
  }
  const dec = new TextDecoder();
  return {
    ok: res.out.success,
    code: res.out.code,
    timedOut: false,
    stdout: dec.decode(res.out.stdout),
    stderr: dec.decode(res.out.stderr),
  };
}

/** Unifies public `factory/config.cue` with `~/.config/pronto/factory.cue`.
 * Returns `{ exists: false }` when the owner's config is absent. */
export async function loadUnifiedConfig() {
  try {
    Deno.statSync(USER_CONFIG_CUE);
  } catch {
    return { exists: false as const, config: null };
  }
  const cueBin = Deno.env.get("CUE") ?? "cue";
  const publicCue = join(REPO_ROOT, "factory", "config.cue");
  const r = await runCmd(cueBin, ["export", publicCue, USER_CONFIG_CUE, "-e", "config", "--out", "json"]);
  if (!r.ok) {
    throw new Error(`failed to unify ${publicCue} with ${USER_CONFIG_CUE}: ${r.stderr.trim()}`);
  }
  return { exists: true as const, config: JSON.parse(r.stdout) };
}

/** Reads a secret from macOS Keychain via `security find-generic-password -w` into memory. */
async function keychainSecret(service: string): Promise<string> {
  const r = await runCmd("security", ["find-generic-password", "-s", service, "-w"]);
  if (!r.ok) throw new Error(`Keychain item '${service}' not found`);
  return r.stdout.trim();
}

/** Extracts Claude OAuth token strictly in-memory (env override, `pronto-factory-claude-token`, or `Claude Code-credentials`). */
async function readClaudeToken(marginMs = 0): Promise<string> {
  const fromEnv = Deno.env.get("CLAUDE_CODE_OAUTH_TOKEN");
  if (fromEnv && fromEnv !== substrateCfg.actorDefaults.placeholderToken) return fromEnv.trim();
  const explicitService = Deno.env.get("PRONTO_FACTORY_CLAUDE_KEYCHAIN");
  const candidates = explicitService
    ? [explicitService]
    : ["pronto-factory-claude-token", "Claude Code-credentials"];
  let expired: string | null = null;
  for (const service of candidates) {
    try {
      const raw = await keychainSecret(service);
      if (!raw) continue;
      if (raw.startsWith("{")) {
        const parsed = JSON.parse(raw) as {
          claudeAiOauth?: { accessToken?: string; expiresAt?: number };
          oauthToken?: string;
          accessToken?: string;
        };
        const tok = parsed.claudeAiOauth?.accessToken ?? parsed.oauthToken ?? parsed.accessToken ?? "";
        if (tok) {
          const exp = checkClaudeTokenExpiry(service, parsed.claudeAiOauth?.expiresAt, Date.now(), marginMs);
          if (!exp.ok) { expired = exp.reason; continue; }
          return tok.trim();
        }
      } else {
        return raw;
      }
    } catch { /* try next candidate */ }
  }
  throw new Error(expired ?? "could not extract Claude OAuth token from Keychain");
}

function vmToolPathPrefix(profile: string): string {
  return `/mnt/lima-colima-${profile}/go-cache/gopath/bin:/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin`;
}

/** Detects whether `kubectl ate` is available directly on macOS or must run inside the Colima VM; in the controller Job it is the pod's own service account. */
export async function resolveKubeTransport(profile: string): Promise<Transport> {
  if (IN_CLUSTER) return selectTransport({ inCluster: true }) as Transport;
  const direct = await runCmd("kubectl", ["ate", "--version"], { timeoutMs: 8000 });
  let hostOk = false;
  if (direct.ok) {
    const nodes = await runCmd("kubectl", ["get", "nodes", "--request-timeout=5s"], { timeoutMs: 8000 });
    hostOk = nodes.ok;
  }
  let vmOk = false;
  if (!hostOk) {
    const vmCheck = await runCmd("colima", [
      "ssh", "--profile", profile, "--",
      "sh", "-c",
      `export PATH="${vmToolPathPrefix(profile)}:$PATH"; [ -r /etc/profile.d/ate-spike.sh ] && . /etc/profile.d/ate-spike.sh; kubectl ate --version >/dev/null && kubectl get nodes >/dev/null`,
    ], { timeoutMs: 12_000 });
    vmOk = vmCheck.ok;
  }
  const picked = selectTransport({ inCluster: false, hostOk, vmOk });
  if (picked === null) throw new Error(`cluster unavailable both locally and inside Colima profile '${profile}'`);
  return picked;
}

const KUBECTL_DEFAULT_TIMEOUT_MS = 180_000;

async function runKubectl(
  transport: Transport,
  profile: string,
  args: string[],
  optsIn: { stdinText?: string; timeoutMs?: number } = {},
) {
  // A hung kubectl must not outlast the run's setup budget: every call has a timeout.
  const opts = { ...optsIn, timeoutMs: optsIn.timeoutMs ?? KUBECTL_DEFAULT_TIMEOUT_MS };
  if (transport === "host") {
    return await runCmd("kubectl", args, opts);
  }
  if (transport === "incluster") {
    return await runCmd("kubectl", inclusterArgs(args, ateTokenFile()), opts);
  }
  const cmdLine = [
    `export PATH="${vmToolPathPrefix(profile)}:$PATH"`,
    "[ -r /etc/profile.d/ate-spike.sh ] && . /etc/profile.d/ate-spike.sh",
    `exec kubectl ${args.map(shellQuote).join(" ")}`,
  ].join("; ");
  return await runCmd("colima", ["ssh", "--profile", profile, "--", "sh", "-c", cmdLine], opts);
}

function allocateLoopbackPort(): number {
  const listener = Deno.listen({ hostname: "127.0.0.1", port: 0 });
  const port = (listener.addr as Deno.NetAddr).port;
  listener.close();
  return port;
}

interface ProxyHandle {
  port: number;
  url: string;
  /** False once the proxy process has exited (a port-forward whose pod went away). */
  alive: () => boolean;
  close: () => Promise<void>;
}

/** Spawns `kubectl <args>` (a long-running proxy or port-forward listening on 127.0.0.1:<port>) on this Mac, or in the VM with the port forwarded
 * back over ssh, and waits until `ready(url)` says the other end answers. */
async function startTunnel(
  transport: Transport,
  profile: string,
  kubectlArgs: string[],
  port: number,
  ready: (url: string) => Promise<boolean>,
  what: string,
  activeProxies: Set<ProxyHandle>,
  timeoutMs = 120_000,
): Promise<ProxyHandle> {
  let child: Deno.ChildProcess;
  if (transport === "host") {
    child = new Deno.Command("kubectl", {
      args: kubectlArgs,
      clearEnv: true,
      env: childEnv(),
      stdin: "null",
      stdout: "null",
      stderr: "null",
    }).spawn();
  } else {
    const sshCfg = join(COLIMA_HOME, "_lima", `colima-${profile}`, "ssh.config");
    const proxyArgs = `kubectl ${kubectlArgs.map(shellQuote).join(" ")}`;
    const remoteCmd = [
      `export PATH="${vmToolPathPrefix(profile)}:$PATH"`,
      "[ -r /etc/profile.d/ate-spike.sh ] && . /etc/profile.d/ate-spike.sh",
      "exec 3<&0",
      `${proxyArgs} </dev/null >/dev/null 2>&1 & p=$!`,
      `(cat <&3 >/dev/null 2>&1 || true; kill -TERM $p 2>/dev/null || true; sleep 1; kill -KILL $p 2>/dev/null || true) </dev/null >/dev/null 2>&1 & w=$!`,
      `exec 3<&-; wait $p; rc=$?; kill $w 2>/dev/null || true; exit $rc`,
    ].join("; ");
    child = new Deno.Command("ssh", {
      args: [
        "-F", sshCfg,
        "-o", "ControlMaster=no",
        "-o", "ControlPath=none",
        "-o", "ExitOnForwardFailure=yes",
        "-o", "ServerAliveInterval=15",
        "-T",
        "-L", `127.0.0.1:${port}:127.0.0.1:${port}`,
        `lima-colima-${profile}`,
        "--",
        "sh", "-c", remoteCmd,
      ],
      clearEnv: true,
      env: childEnv(),
      stdin: "piped",
      stdout: "null",
      stderr: "null",
    }).spawn();
  }

  let exited = false;
  let exitCode = 0;
  const statusPromise = child.status.then((s) => {
    exited = true;
    exitCode = s.code;
  }).catch(() => {
    exited = true;
  });

  const url = `http://127.0.0.1:${port}`;
  const handle: ProxyHandle = {
    port,
    url,
    alive: () => !exited,
    close: async () => {
      activeProxies.delete(handle);
      if (transport === "colima") {
        try { await child.stdin.close(); } catch { /* already closed */ }
      }
      try { child.kill("SIGTERM"); } catch { /* already dead */ }
      await Promise.race([statusPromise, new Promise((r) => setTimeout(r, 500))]);
      try { child.kill("SIGKILL"); } catch { /* already dead */ }
      await Promise.race([statusPromise, new Promise((r) => setTimeout(r, 1500))]);
    },
  };
  activeProxies.add(handle);

  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (exited) {
      await handle.close();
      throw new Error(`proxy for ${what} exited prematurely (code ${exitCode})`);
    }
    try {
      if (await ready(url)) return handle;
    } catch { /* wait until the tunnel and its far end respond */ }
    await new Promise((r) => setTimeout(r, 1000));
  }
  await handle.close();
  throw new Error(`timed out waiting for ${what} on ${url}`);
}

/** Spawns `kubectl ate proxy actor <actorName> <localPort>:8080 -a <atespace>` on 127.0.0.1 and waits for `/readyz`. */
function startActorProxy(
  transport: Transport,
  profile: string,
  atespace: string,
  actorName: string,
  activeProxies: Set<ProxyHandle>,
  timeoutMs = 120_000,
): Promise<ProxyHandle> {
  const ready = async (url: string) => {
    const r = await fetch(`${url}/readyz`, { signal: AbortSignal.timeout(2000) });
    await r.body?.cancel();
    return r.ok;
  };
  if (transport === "incluster") return startInclusterActorProxy(atespace, actorName, ready, activeProxies, timeoutMs);
  const port = allocateLoopbackPort();
  return startTunnel(transport, profile, ["ate", "proxy", "actor", actorName, `${port}:8080`, "-a", atespace], port, ready, `actor ${actorName} /readyz`, activeProxies, timeoutMs);
}

/** In the controller pod: a loopback listener tunnelling to the actor through atenet-router with the pod's own certificate (factory/actorproxy.ts), up once the actor answers. */
async function startInclusterActorProxy(
  atespace: string,
  actorName: string,
  ready: (url: string) => Promise<boolean>,
  activeProxies: Set<ProxyHandle>,
  timeoutMs: number,
): Promise<ProxyHandle> {
  const dir = Deno.env.get(CONTROLLER_ENV.routerDir) ?? "";
  const p = startRouterProxy({ dir, atespace, actor: actorName, remotePort: substrateCfg.actorDefaults.port, warn: (l) => console.error(l) });
  const handle: ProxyHandle = {
    port: p.port,
    url: p.url,
    alive: p.alive,
    close: async () => {
      activeProxies.delete(handle);
      await p.close();
    },
  };
  activeProxies.add(handle);
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      if (await ready(handle.url)) return handle;
    } catch { /* wait until the tunnel and its far end respond */ }
    await new Promise((r) => setTimeout(r, 1000));
  }
  await handle.close();
  throw new Error(`timed out waiting for actor ${actorName} /readyz through the router`);
}

/** `kubectl port-forward` to the meter's state port (never through the actors' route: the Mac is the controller here), up once any HTTP answer comes back. */
export function startMeterTunnel(transport: Transport, profile: string, activeProxies: Set<ProxyHandle>): Promise<ProxyHandle> {
  if (transport === "incluster") {
    // In the pod the meter's Service is reached by name (its NetworkPolicy admits this pod's role label): nothing to forward, nothing to close.
    const url = inclusterMeterUrl();
    const handle: ProxyHandle = { port: meterRules.ports.state, url, alive: () => true, close: () => { activeProxies.delete(handle); return Promise.resolve(); } };
    activeProxies.add(handle);
    return Promise.resolve(handle);
  }
  const port = allocateLoopbackPort();
  const d = meterRules.deploy;
  return startTunnel(transport, profile, ["-n", d.namespace, "port-forward", `svc/${d.name}`, `${port}:${meterRules.ports.state}`, "--address", "127.0.0.1"], port, async (url) => {
    const r = await fetch(`${url}/v1/runs/${"0".repeat(8)}`, { signal: AbortSignal.timeout(2000) });
    await r.body?.cancel();
    return true;
  }, "the meter's state API", activeProxies, 60_000);
}

const GIT_TIMEOUT_MS = 120_000;
const GITLEAKS_TIMEOUT_MS = 300_000;
const UPLOAD_CHUNK_BYTES = 32 * 1024 * 1024;
const MAX_TRANSFER_BYTES = 512 * 1024 * 1024;
const SHALLOW_THRESHOLD_BYTES = 64 * 1024 * 1024;

const UPLOAD_CHUNK_TIMEOUT_MS = 5 * 60_000;
const DOWNLOAD_TIMEOUT_MS = 10 * 60_000;

/** The phase's signal (when given) together with a deadline of the transfer's own. */
function transferSignal(signal: AbortSignal | undefined, ms: number): AbortSignal {
  return AbortSignal.any([AbortSignal.timeout(ms), ...(signal ? [signal] : [])]);
}

/** The session id (the file's name) of the newest `.jsonl` transcript under `dir`, or null when there is none. */
function newestTranscriptSession(dir: string): string | null {
  let best: { id: string; mtime: number } | null = null;
  const walk = (d: string): void => {
    let entries: Deno.DirEntry[];
    try { entries = [...Deno.readDirSync(d)]; } catch { return; }
    for (const e of entries) {
      const p = join(d, e.name);
      if (e.isDirectory) walk(p);
      else if (e.isFile && e.name.endsWith(".jsonl")) {
        const m = Deno.statSync(p).mtime?.getTime() ?? 0;
        if (best === null || m > best.mtime) best = { id: e.name.slice(0, -".jsonl".length), mtime: m };
      }
    }
  };
  walk(dir);
  return (best as { id: string } | null)?.id ?? null;
}

/** The image's npm cache was warmed for one hatch-src lockfile (sandbox/actor/hatch-deps.sh): null when /work/repo matches it, else why not. */
async function hatchDepsFailure(proxyUrl: string, signal?: AbortSignal): Promise<string | null> {
  const r = await actorRunProcess(proxyUrl, {
    command: "/usr/local/lib/factory-actor/hatch-deps.sh check /work/repo",
    cwd: "/work",
    timeoutMs: 60_000,
  }, { abortSignal: signal });
  if (r.code === 0) return null;
  return r.stderr.trim() || `hatch-deps check failed (status ${r.status}, code ${r.code})`;
}

/** PRONTO-3630: seed Actor 1's checkout with the unit suites' green-run records the image kept (substrate.js seedUnitPlan, sandbox/actor/seed-unit.sh), so its first plain
 * `./saytw test` reports unchanged suites cached. Never fails the run: a refusal or a failed seed is logged and the gate simply runs the suites. `.task/` is gitignored in the target. */
async function seedUnitRecords(proxyUrl: string, app: string, signal?: AbortSignal): Promise<string> {
  const plan = seedUnitPlan(app);
  if ("refuse" in plan) return `not seeded: ${plan.refuse}`;
  try {
    const r = await actorRunProcess(proxyUrl, { command: plan.command, cwd: "/work", timeoutMs: 60_000 }, { abortSignal: signal });
    return r.code === 0 ? (r.stdout.trim() || "nothing to seed") : `seed failed (code ${r.code}): ${r.stderr.trim()}`;
  } catch (e) {
    return `seed failed: ${e instanceof Error ? e.message : String(e)}`;
  }
}

/** The actor image carries the sayt the checkout's saytw pins (substrate.js saytVersionRefusal): null when it does, else why not. A target with no saytw passes. */
async function saytVersionFailure(proxyUrl: string, signal?: AbortSignal): Promise<string | null> {
  const r = await actorRunProcess(proxyUrl, {
    command: "cat /usr/local/lib/factory-actor/sayt-version 2>/dev/null; echo '---saytw---'; cat /work/repo/apps/brawl-chess/saytw 2>/dev/null; true",
    cwd: "/work",
    timeoutMs: 60_000,
  }, { abortSignal: signal });
  if (r.code !== 0) return `sayt version check failed (status ${r.status}, code ${r.code}): ${r.stderr.trim()}`;
  const [image, saytw] = r.stdout.split("---saytw---\n");
  return saytVersionRefusal({ image: image.trim() || null, saytw: saytw === undefined || saytw === "" ? null : saytw });
}

/** The actor's PID 1 is tini (substrate.js initRefusal): null when it is, else why not. */
async function initFailure(proxyUrl: string, signal?: AbortSignal): Promise<string | null> {
  const r = await actorRunProcess(proxyUrl, {
    command: "cat /proc/1/comm",
    cwd: "/work",
    timeoutMs: 60_000,
  }, { abortSignal: signal });
  if (r.code !== 0) return `init check failed (status ${r.status}, code ${r.code}): ${r.stderr.trim()}`;
  return initRefusal(r.stdout);
}

/** PRONTO-3764: the actor's cue-budget wrapper would engage there (substrate.js cueBudgetRefusal): null when it will, else why not. One fixed-format report in the
 * dev user's login shell (the environment the gate runs with): one `marker <name>` line per container marker machine/cue's passthrough reads, then `wrapper present`
 * or `wrapper missing`, then the `cue` line (what `command -v cue` resolves to, reported only, never refused on). */
async function cueBudgetFailure(proxyUrl: string, signal?: AbortSignal): Promise<string | null> {
  const r = await actorRunProcess(proxyUrl, {
    command: "if [ -e /.dockerenv ]; then echo 'marker /.dockerenv'; fi; "
      + "if [ -e /run/.containerenv ]; then echo 'marker /run/.containerenv'; fi; "
      + "if [ -n \"$KUBERNETES_SERVICE_HOST\" ]; then echo 'marker KUBERNETES_SERVICE_HOST'; fi; "
      + "W=/home/dev/.local/share/pronto/cue-budget/cue; "
      + "if [ -f \"$W\" ] && [ -x \"$W\" ]; then echo 'wrapper present'; else echo 'wrapper missing'; fi; "
      + "echo \"cue $(command -v cue 2>/dev/null)\"; true",
    cwd: "/work",
    timeoutMs: 60_000,
  }, { abortSignal: signal });
  if (r.code !== 0) return `cue-budget check failed (status ${r.status}, code ${r.code}): ${r.stderr.trim()}`;
  return cueBudgetRefusal(r.stdout);
}

async function actorUploadFile(proxyUrl: string, localPath: string, remotePath: string, signal?: AbortSignal) {
  const st = Deno.lstatSync(localPath);
  if (!st.isFile || st.isSymlink || st.size > MAX_TRANSFER_BYTES) {
    throw new Error(`refused upload of non-regular or oversized file (${st.size} bytes): ${localPath}`);
  }
  const file = await Deno.open(localPath, { read: true });
  try {
    let chunkIndex = 0;
    let lastResult: unknown = null;
    const buf = new Uint8Array(UPLOAD_CHUNK_BYTES);
    for (;;) {
      let filled = 0;
      while (filled < buf.byteLength) {
        const n = await file.read(buf.subarray(filled));
        if (n === null) break;
        filled += n;
      }
      if (filled === 0 && chunkIndex > 0) break;
      const appendQs = chunkIndex > 0 ? "&append=1" : "";
      const body = buf.subarray(0, filled);
      const resp = await fetch(`${proxyUrl}/upload?path=${encodeURIComponent(remotePath)}${appendQs}`, {
        method: "POST",
        headers: { "content-type": "application/octet-stream" },
        body,
        signal: transferSignal(signal, UPLOAD_CHUNK_TIMEOUT_MS),
      });
      const text = await resp.text();
      if (!resp.ok) {
        throw new Error(`actor upload ${remotePath} chunk ${chunkIndex} failed (${resp.status}): ${text}`);
      }
      lastResult = JSON.parse(text);
      chunkIndex++;
      if (filled < buf.byteLength) break;
    }
    return lastResult;
  } finally {
    file.close();
  }
}

async function actorDownloadFile(proxyUrl: string, remotePath: string, localPath: string, signal?: AbortSignal) {
  const resp = await fetch(`${proxyUrl}/download?path=${encodeURIComponent(remotePath)}`, { signal: transferSignal(signal, DOWNLOAD_TIMEOUT_MS) });
  if (!resp.ok) {
    const errText = await resp.text().catch(() => "");
    throw new Error(`actor download ${remotePath} failed (${resp.status}): ${errText}`);
  }
  const cl = Number(resp.headers.get("content-length") ?? 0);
  if (Number.isFinite(cl) && cl > MAX_TRANSFER_BYTES) {
    await resp.body?.cancel();
    throw new Error(`actor download ${remotePath} exceeds ${MAX_TRANSFER_BYTES} bytes`);
  }
  Deno.mkdirSync(dirname(localPath), { recursive: true, mode: 0o700 });
  const file = await Deno.open(localPath, { write: true, create: true, truncate: true, mode: 0o600 });
  let total = 0;
  try {
    if (resp.body) {
      const reader = resp.body.getReader();
      for (;;) {
        const { done, value } = await reader.read();
        if (done) break;
        if (!value) continue;
        total += value.byteLength;
        if (total > MAX_TRANSFER_BYTES) {
          await reader.cancel().catch(() => {});
          throw new Error(`actor download ${remotePath} exceeded ${MAX_TRANSFER_BYTES} bytes`);
        }
        let written = 0;
        while (written < value.byteLength) {
          written += await file.write(value.subarray(written));
        }
      }
    }
  } finally {
    file.close();
  }
  return total;
}

interface ActorProcessResult {
  jobId: string;
  status: string;
  code: number | null;
  timedOut: boolean;
  stdout: string;
  stderr: string;
  durationMs: number | null;
}

/** Waits `ms`, or less when `signal` aborts: the caller's next look at the signal then ends the run, so a retry's backoff never holds an eviction. */
function sleepOrAbort(ms: number, signal?: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    if (signal?.aborted) return resolve();
    const done = () => { clearTimeout(t); signal?.removeEventListener("abort", done); resolve(); };
    const t = setTimeout(done, ms);
    signal?.addEventListener("abort", done, { once: true });
  });
}

/** Dispatches async `POST /process` and polls `GET /process/:id` so long commands avoid `atenet-router`'s 5-min idle timeout.
 * A poll that atenet-router or the actor's proxy answers badly, or that never lands, is retried while `actorPoll` allows it
 * (substrate.js `pollErrorVerdict`): a router that blips for one poll must not end a five-hour run. Past the retries the failure is thrown
 * with what the poll answered, and the caller reads the actor's own state (`actorGoneVerdict`) before it closes the attempt. */
async function actorRunProcess(
  proxyUrl: string,
  req: { command: string | string[]; cwd?: string; env?: Record<string, string>; stdin?: string; timeoutMs?: number },
  opts: { abortSignal?: AbortSignal; pollMs?: number } = {},
): Promise<ActorProcessResult> {
  const startResp = await fetch(`${proxyUrl}/process`, {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify(req),
    signal: opts.abortSignal,
  });
  const startText = await startResp.text();
  if (!startResp.ok) {
    throw new Error(`POST /process failed (${startResp.status}): ${startText}`);
  }
  const { jobId } = JSON.parse(startText) as { jobId: string };
  const pollMs = opts.pollMs ?? 2000;
  // How long the poll has failed in a row, and when the last good answer came: `pollErrorVerdict`'s two bounds.
  let consecutive = 0;
  let lastOkMs = Date.now();
  for (;;) {
    if (opts.abortSignal?.aborted) {
      const why = opts.abortSignal.reason;
      throw why instanceof Error ? why : new Error(String(why ?? "aborted"));
    }
    let answered: { ok: boolean; status: number; text: string } | null = null;
    let failed: Error | null = null;
    try {
      const pollResp = await fetch(`${proxyUrl}/process/${encodeURIComponent(jobId)}`, {
        signal: transferSignal(opts.abortSignal, 15_000),
      });
      answered = { ok: pollResp.ok, status: pollResp.status, text: await pollResp.text() };
    } catch (e) {
      // The run's own phase abort (an eviction, a deadline, a signal) ends the run here: it is never polled again, whatever the verdict says.
      if (opts.abortSignal?.aborted) throw e;
      failed = e as Error;
    }
    const sinceOkMs = Date.now() - lastOkMs;
    if (failed !== null) {
      const verdict = pollErrorVerdict({ errName: failed.name, consecutive, sinceOkMs }, substrateCfg.actorPoll);
      if (verdict.action === "retry") {
        consecutive += 1;
        await sleepOrAbort(verdict.waitMs, opts.abortSignal);
        continue;
      }
      throw failed;
    }
    if (!answered!.ok) {
      const verdict = pollErrorVerdict({ status: answered!.status, consecutive, sinceOkMs }, substrateCfg.actorPoll);
      if (verdict.action === "retry") {
        consecutive += 1;
        await sleepOrAbort(verdict.waitMs, opts.abortSignal);
        continue;
      }
      // The body is the actor's proxy's (untrusted): one capped line, since the message reaches the run's log.
      throw new Error(`GET /process/${jobId} failed (${answered!.status}): ${safeLogText(answered!.text, 200)}`);
    }
    consecutive = 0;
    lastOkMs = Date.now();
    const status = JSON.parse(answered!.text) as ActorProcessResult;
    if (status.status !== "running") return status;
    await new Promise((r) => setTimeout(r, pollMs));
  }
}

async function ensureNamespaceAndAtespace(transport: Transport, profile: string) {
  // The namespaces, the atespace and the credential provider's policy are `substrate up`'s (a cluster-admin's): the controller has no right to make them.
  if (transport === "incluster") return;
  const nsJson = JSON.stringify({
    apiVersion: "v1",
    kind: "Namespace",
    // Its pods may call ate-api-server (the install's NetworkPolicy admits namespaces with this label; its worker pods are excluded): the controller Job is one.
    metadata: { name: substrateCfg.namespace, labels: substrateCfg.controllerJob.namespaceLabels },
  });
  const nsRes = await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: nsJson });
  if (!nsRes.ok) throw new Error(`failed to ensure namespace ${substrateCfg.namespace}: ${nsRes.stderr.trim()}`);
  const keysNsRes = await runKubectl(transport, profile, ["apply", "-f", "-"], {
    stdinText: JSON.stringify({ apiVersion: "v1", kind: "Namespace", metadata: { name: substrateCfg.runKeys.namespace } }),
  });
  if (!keysNsRes.ok) throw new Error(`failed to ensure namespace ${substrateCfg.runKeys.namespace}: ${keysNsRes.stderr.trim()}`);

  const getAte = await runKubectl(transport, profile, ["ate", "get", "atespace", substrateCfg.atespace]);
  if (!getAte.ok) {
    const crAte = await runKubectl(transport, profile, ["ate", "create", "atespace", substrateCfg.atespace]);
    if (!crAte.ok && !/already exists/i.test(crAte.stderr)) {
      throw new Error(`failed to create atespace ${substrateCfg.atespace}: ${crAte.stderr.trim()}`);
    }
  }

  const cmJson = JSON.stringify(namespacePolicyConfigMap(substrateCfg.atespace, [substrateCfg.runKeys.namespace]));
  const cmRes = await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: cmJson });
  if (!cmRes.ok) {
    throw new Error(`failed to apply k8s-credential-provider-namespace-policy: ${cmRes.stderr.trim()}`);
  }
}

/** Provisions `claude-oauth` Kubernetes Secret strictly via stdin (never disk or argv). */
async function provisionClaudeSecret(transport: Transport, profile: string, token: string) {
  await ensureNamespaceAndAtespace(transport, profile);
  if (transport === "host") {
    const dry = await runCmd("kubectl", [
      "create", "secret", "generic", substrateCfg.secret.name,
      "-n", substrateCfg.secret.namespace,
      `--from-file=${substrateCfg.secret.key}=/dev/stdin`,
      "--dry-run=client", "-o", "json",
    ], { stdinText: token, timeoutMs: 20_000 });
    if (!dry.ok) throw new Error(`kubectl create secret dry-run failed: ${dry.stderr.trim()}`);
    const clear = await runCmd("kubectl", secretAnnotationClearArgs(substrateCfg.secret.name, substrateCfg.secret.namespace), { timeoutMs: 20_000 });
    if (!annotationClearTolerated(clear)) throw new Error(`kubectl annotate secret failed: ${clear.stderr.trim()}`);
    const apply = await runCmd("kubectl", secretApplyArgs(), { stdinText: dry.stdout, timeoutMs: 20_000 });
    if (!apply.ok) throw new Error(`kubectl apply secret failed: ${apply.stderr.trim()}`);
    return;
  }
  const cmdLine = [
    `export PATH="${vmToolPathPrefix(profile)}:$PATH"`,
    "[ -r /etc/profile.d/ate-spike.sh ] && . /etc/profile.d/ate-spike.sh",
    `if kubectl get secret ${shellQuote(substrateCfg.secret.name)} -n ${shellQuote(substrateCfg.secret.namespace)} -o name >/dev/null 2>&1; then kubectl ${secretAnnotationClearArgs(substrateCfg.secret.name, substrateCfg.secret.namespace).map(shellQuote).join(" ")} || exit 1; fi`,
    `kubectl create secret generic ${shellQuote(substrateCfg.secret.name)} -n ${shellQuote(substrateCfg.secret.namespace)} --from-file=${shellQuote(`${substrateCfg.secret.key}=/dev/stdin`)} --dry-run=client -o yaml | kubectl ${secretApplyArgs().join(" ")}`,
  ].join("; ");
  const res = await runCmd("colima", ["ssh", "--profile", profile, "--", "sh", "-c", cmdLine], {
    stdinText: token,
    timeoutMs: 20_000,
  });
  if (!res.ok) throw new Error(`failed to provision Secret ${substrateCfg.secret.name}: ${res.stderr.trim()}`);
}

/** Waits for an in-flight create to settle, at most `ms`; returns whether it settled (the creates' own 20 s timeouts keep it under 30 s): a settled create only proves the local child exited (a killed
 * `colima ssh` can leave the remote `kubectl apply` still landing), so the teardown that follows deletes by name regardless. */
async function settlePending(pending: Promise<unknown> | null, ms = substrateCfg.controllerJob.teardown.pendingS * 1000): Promise<boolean> {
  if (!pending) return true;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const settled = await Promise.race([pending.then(() => true, () => true), new Promise<boolean>((r) => { timer = setTimeout(() => r(false), ms); })]);
  clearTimeout(timer);
  return settled;
}

/** Deletes an actor's egress policy then the actor; returns what leaked (empty when both are confirmed gone). */
async function teardownActor(transport: Transport, profile: string, actor: string): Promise<string[]> {
  const leaks: string[] = [];
  const pol = await runKubectl(transport, profile, ["ate", "delete", "egress-policy", actor, "-a", substrateCfg.atespace], { timeoutMs: 20_000 })
    .catch((e) => ({ ok: false, stderr: String(e), stdout: "" }));
  if (!secretDeleteSucceeded(pol, actor)) leaks.push(`egress-policy/${actor}: ${String(pol.stderr ?? "").trim()}`);
  const act = await runKubectl(transport, profile, ["ate", "delete", "actor", actor, "-a", substrateCfg.atespace], { timeoutMs: 20_000 })
    .catch((e) => ({ ok: false, stderr: String(e), stdout: "" }));
  if (!secretDeleteSucceeded(act, actor)) leaks.push(`actor/${actor}: ${String(act.stderr ?? "").trim()}`);
  return leaks;
}

/** The controller's side of one run's key and meter registration (PRONTO-3361): the key Secret in the run-key namespace, the registration at the
 * meter's state API (through a port-forward, with a projected token of the controller's ServiceAccount) and its state, for the watcher. */
export interface MeterRun {
  runId: string;
  runKey: string;
  /** What teardown still has to undo: set before the create, so a half-applied one is deleted too. */
  secretCreated: boolean;
  registered: boolean;
  tunnel: ProxyHandle | null;
  /** Where its tunnels are tracked (closed with the run), and how many times a dead one has been reopened. */
  tunnels: Set<ProxyHandle> | null;
  reopens: number;
  token: { value: string; at: number } | null;
}

export function newMeterRun(runId: string = crypto.randomUUID()): MeterRun {
  return { runId, runKey: newRunKey(crypto.getRandomValues(new Uint8Array(substrateCfg.runKeys.keyBytes))), secretCreated: false, registered: false, tunnel: null, tunnels: null, reopens: 0, token: null };
}

/** A projected token of the controller's ServiceAccount for the state API's audience (`kubectl create token`), kept for half its life. */
async function controllerToken(transport: Transport, profile: string, mr: MeterRun): Promise<string> {
  // In the pod the kubelet keeps the projected token (audience `meter.state.audience`) fresh: it is read from the file on every call, never cached.
  if (transport === "incluster") {
    const value = Deno.readTextFileSync(meterTokenFile()).trim();
    if (value === "") throw new Error("the projected meter token is empty");
    return value;
  }
  if (mr.token && Date.now() - mr.token.at < substrateCfg.controller.tokenRefreshMs) return mr.token.value;
  const d = meterRules.deploy;
  const res = await runKubectl(transport, profile, [
    "create", "token", d.controllerServiceAccount, "-n", d.namespace, `--audience=${meterRules.state.audience}`, `--duration=${substrateCfg.controller.tokenTtlS}s`,
  ], { timeoutMs: 20_000 });
  const value = res.stdout.trim();
  if (!res.ok || value === "") throw new Error(`could not create a token for ServiceAccount ${d.controllerServiceAccount}: ${redactSecrets(res.stderr.trim(), [value])}`);
  mr.token = { value, at: Date.now() };
  return value;
}

/** One call to the meter's state API through the run's tunnel (a Uint8Array body is sent as it is, anything else as JSON). A run whose tunnel was closed by
 * its teardown opens one again here: the attempt's last move is made after it. */
export async function meterCall(transport: Transport, profile: string, mr: MeterRun, method: string, path: string, body?: unknown): Promise<{ status: number; json: unknown; bytes: Uint8Array }> {
  if (!mr.tunnel) {
    if (!mr.tunnels) throw new Error("no tunnel to the meter's state API");
    mr.tunnel = await startMeterTunnel(transport, profile, mr.tunnels);
  }
  // A port-forward dies with its pod (a meter restart): reopen it, a bounded number of times.
  if (!mr.tunnel.alive()) {
    if (mr.reopens >= substrateCfg.controller.tunnelReopens || !mr.tunnels) throw new Error("the tunnel to the meter's state API is down and cannot be reopened");
    mr.reopens++;
    await mr.tunnel.close().catch(() => {});
    mr.tunnel = await startMeterTunnel(transport, profile, mr.tunnels);
  }
  const token = await controllerToken(transport, profile, mr);
  const raw = body instanceof Uint8Array;
  const r = await fetch(`${mr.tunnel.url}${path}`, {
    method,
    headers: { authorization: `Bearer ${token}`, ...(body !== undefined ? { "content-type": raw ? "application/octet-stream" : "application/json" } : {}) },
    body: body === undefined ? undefined : raw ? body as unknown as BodyInit : JSON.stringify(body),
    signal: AbortSignal.timeout(raw ? 120_000 : 15_000),
  });
  const bytes = new Uint8Array(await r.arrayBuffer());
  const text = new TextDecoder().decode(bytes);
  let json: unknown = null;
  try { json = text ? JSON.parse(text) : null; } catch { /* not JSON */ }
  return { status: r.status, json, bytes };
}

/** Creates the run's key Secret (from stdin, never argv), opens the tunnel and registers the run with its caps. */
async function startMeterRun(
  transport: Transport,
  profile: string,
  mr: MeterRun,
  reg: { issue: string; upstream?: string; caps: { attempt: number; issue: number; week: number } },
  tunnels: Set<ProxyHandle>,
) {
  mr.secretCreated = true;
  mr.tunnels = tunnels;
  const created = await runKubectl(transport, profile, runKeySecretCreateArgs(mr.runId), { stdinText: mr.runKey, timeoutMs: 20_000 });
  if (!created.ok) throw new Error(`could not create the run key Secret: ${redactSecrets(created.stderr.trim(), [mr.runKey])}`);
  mr.tunnel ??= await startMeterTunnel(transport, profile, tunnels);
  const body = meterRegistration({ runId: mr.runId, issue: reg.issue, key: mr.runKey, ...(reg.upstream ? { upstream: reg.upstream } : {}), caps: reg.caps });
  mr.registered = true;
  const res = await meterCall(transport, profile, mr, "POST", "/v1/runs", body);
  if (res.status !== 201) {
    mr.registered = false;
    throw new Error(`the meter refused the run registration (${res.status}): ${redactSecrets(JSON.stringify(res.json), [mr.runKey])}`);
  }
}

/** The run's state at the meter, or null when the meter does not answer (the next poll asks again). */
async function meterStatus(transport: Transport, profile: string, mr: MeterRun): Promise<Record<string, unknown> | null> {
  try {
    const res = await meterCall(transport, profile, mr, "GET", `/v1/runs/${mr.runId}`);
    return res.status === 200 ? res.json as Record<string, unknown> : null;
  } catch {
    return null;
  }
}

/** Revokes the run's key at the meter (its calls stay in the ledger), then closes the tunnel. A failure is logged, not a leak: the Secret that
 * held the key is deleted next, so nothing is left that could present it. */
async function endMeterRun(transport: Transport, profile: string, mr: MeterRun) {
  if (mr.registered && mr.tunnel) {
    try {
      const res = await meterCall(transport, profile, mr, "DELETE", `/v1/runs/${mr.runId}`);
      if (res.status === 204 || res.status === 404) mr.registered = false;
      else console.error(`meter: run key not revoked (${res.status}); its Secret is deleted`);
    } catch (e) {
      console.error(`meter: run key not revoked (${(e as Error).message}); its Secret is deleted`);
    }
  }
  if (mr.tunnel) await mr.tunnel.close().catch(() => {});
  mr.tunnel = null;
}

/** Deletes the run's key Secret and requires `get` to say NotFound; throws when it is still there (the caller counts a leak). */
async function deleteRunKeySecret(transport: Transport, profile: string, mr: MeterRun) {
  let last = "";
  for (let i = 0; i < 4; i++) {
    const del = await runKubectl(transport, profile, runKeySecretDeleteArgs(mr.runId), { timeoutMs: 15_000 }).catch((e) => ({ ok: false, stderr: String(e), stdout: "" }));
    const get = await runKubectl(transport, profile, runKeySecretGetArgs(mr.runId), { timeoutMs: 15_000 }).catch((e) => ({ ok: false, stderr: String(e), stdout: "" }));
    if (del.ok && get.ok && String(get.stdout ?? "").trim() === "") {
      mr.secretCreated = false;
      return;
    }
    last = String((del.ok ? get.stderr : del.stderr) ?? "").trim() || "still present";
    await new Promise((r) => setTimeout(r, 1000 * (i + 1)));
  }
  throw new Error(`run key Secret for ${mr.runId} not confirmed gone: ${last}`);
}

/** The runs the meter holds an active attempt for (live whatever their actors do at the moment), or null when it cannot be asked: then nothing is swept. */
async function liveRunIds(transport: Transport, profile: string): Promise<string[] | null> {
  if ((await meterReady(transport, profile)) !== null) return null;
  const tunnels = new Set<ProxyHandle>();
  const mr: MeterRun = { runId: "sweep", runKey: "", secretCreated: false, registered: false, tunnel: null, tunnels, reopens: 0, token: null };
  try {
    const res = await meterCall(transport, profile, mr, "GET", "/v1/attempts");
    return res.status === 200 ? activeRunIdsOf(res.json) : null;
  } catch {
    return null;
  } finally {
    for (const t of [...tunnels]) await t.close().catch(() => {});
  }
}

/** Deletes run-key Secrets of runs with no active attempt (a controller that died before its teardown) and revokes their registrations at the meter.
 * A Secret younger than `controller.sweepGraceMs` is left. Anything not readable is left alone. Returns the run ids swept. */
async function sweepRunKeys(transport: Transport, profile: string, live: string[]): Promise<string[]> {
  const secs = await runKubectl(transport, profile, ["get", "secrets", "-n", substrateCfg.runKeys.namespace, "-o", "json"], { timeoutMs: 20_000 }).catch(() => null);
  if (!secs?.ok) return [];
  let secrets: { name: string; createdAt: string }[];
  try {
    secrets = (JSON.parse(secs.stdout).items ?? []).map((i: { metadata: { name: string; creationTimestamp: string } }) => ({ name: i.metadata.name, createdAt: i.metadata.creationTimestamp }));
  } catch {
    return [];
  }
  const stale = staleRunKeys(secrets, live, Date.now());
  if (stale.length === 0) return [];
  const tunnels = new Set<ProxyHandle>();
  const swept: string[] = [];
  const meterUp = true;
  for (const runId of stale) {
    const mr: MeterRun = { runId, runKey: "", secretCreated: true, registered: meterUp, tunnel: null, tunnels, reopens: 0, token: null };
    try {
      if (meterUp) {
        mr.tunnel ??= await startMeterTunnel(transport, profile, tunnels);
        await endMeterRun(transport, profile, mr).catch(() => {});
      }
      await deleteRunKeySecret(transport, profile, mr);
      swept.push(runId);
    } catch (e) {
      console.error(`sweep: run key ${runId} not removed: ${(e as Error).message}`);
    }
  }
  for (const t of [...tunnels]) await t.close().catch(() => {});
  return swept;
}

/** Checks, before any run or probe spends anything, that the meter can serve it: its image is built and applied, it is available and the Claude Secret it mounts exists. */
async function meterReady(transport: Transport, profile: string): Promise<string | null> {
  if (meterImagePending()) return "the meter's image is not built yet (factory/meter.cue deploy.image); see factory/README.md";
  const d = meterRules.deploy;
  const dep = await runKubectl(transport, profile, ["get", "deployment", d.name, "-n", d.namespace, "-o", "jsonpath={.status.availableReplicas}"], { timeoutMs: 20_000 });
  if (!dep.ok || Number(dep.stdout.trim() || 0) < 1) return `the meter is not available (kubectl get deployment ${d.name}: ${dep.ok ? "no replica ready" : dep.stderr.trim()}); run substrate up`;
  // The controller Job has no right to read the Claude Secret (and must not): the meter mounts it, so an available meter has it.
  if (transport === "incluster") return null;
  const sec = await runKubectl(transport, profile, ["get", "secret", d.claudeSecret.name, "-n", d.claudeSecret.namespace, "-o", "name", "--ignore-not-found"], { timeoutMs: 20_000 });
  if (!sec.ok || sec.stdout.trim() === "") return `Secret ${d.claudeSecret.namespace}/${d.claudeSecret.name} (the Claude token the meter holds) does not exist; run substrate provision-secret`;
  return null;
}

/** Creates a run's ActorTemplates, one per role (`fa-<runId>-implement`, `fa-<runId>-verify`). Each name is added to `created` before its create, so a create that
 * landed but reported an error is still deleted at teardown. A name is never reused (run ids are UUIDs): nothing is recreated, nothing is left for a live actor to block. */
async function createRunTemplates(transport: Transport, profile: string, runId: string, created: Set<string>, implementEnv: { name: string; value: string }[] = []) {
  for (const role of ["implement", "verify"] as const) {
    const manifest = actorTemplateManifest(runId, role, substrateCfg, null, role === "implement" ? implementEnv : []);
    created.add(manifest.metadata.name);
    const res = await runKubectl(transport, profile, ["ate", "create", "actor-template", "-f", "-"], { stdinText: JSON.stringify(manifest) });
    if (!res.ok) throw new Error(`failed to create actor-template ${manifest.metadata.name}: ${res.stderr.trim()}`);
  }
}

/** Deletes a run's ActorTemplates (after its actors are gone); the names it could not confirm gone are returned as leaks. */
async function deleteRunTemplates(transport: Transport, profile: string, created: Set<string>): Promise<string[]> {
  const leaks: string[] = [];
  for (const name of [...created]) {
    const res = await runKubectl(transport, profile, ["ate", "delete", "actor-template", name, "-a", substrateCfg.atespace], { timeoutMs: 20_000 })
      .catch((e) => ({ ok: false, stderr: String(e), stdout: "" }));
    if (templateDeleteSucceeded(res, name)) created.delete(name);
    else leaks.push(`actor-template/${name}: ${String(res.stderr ?? "").trim()}`);
  }
  return leaks;
}

/** Deletes the per-run ActorTemplates a dead controller left (older than the sweep's grace, no active attempt of the run at the meter), at `substrate up` and at each run's start.
 * Returns the run ids it cleaned. */
async function sweepRunTemplates(transport: Transport, profile: string, live: string[]): Promise<string[]> {
  const tpls = await runKubectl(transport, profile, ["ate", "get", "actor-templates", "-a", substrateCfg.atespace, "-o", "json"], { timeoutMs: 20_000 }).catch(() => null);
  if (!tpls?.ok) return [];
  let templates: { name: string; createdAt: string }[];
  try {
    const parsed = JSON.parse(tpls.stdout || "{}");
    const list: { metadata?: { name?: string; createTime?: string } }[] = parsed.actorTemplates ?? parsed.items ?? [];
    templates = list.map((t) => ({ name: t.metadata?.name ?? "", createdAt: t.metadata?.createTime ?? "" }));
  } catch {
    return [];
  }
  const swept: string[] = [];
  for (const runId of staleRunTemplates(templates, live, Date.now())) {
    const names = new Set(templates.filter((t) => parseActorTemplateName(t.name)?.runId === runId).map((t) => t.name));
    const leaks = await deleteRunTemplates(transport, profile, names);
    if (leaks.length === 0) swept.push(runId);
    else for (const l of leaks) console.error(`sweep: ${l}`);
  }
  return swept;
}

/** Both sweeps, when the meter says which runs are live; with no answer from it nothing is swept (a live run's templates must never go). Returns what it swept. */
async function sweepLeftovers(transport: Transport, profile: string, say: (line: string) => void) {
  const live = await liveRunIds(transport, profile);
  if (live === null) {
    say("sweep skipped: the meter cannot say which runs are live");
    return;
  }
  const keys = await sweepRunKeys(transport, profile, live);
  if (keys.length > 0) say(`swept ${keys.length} stale run key(s)`);
  const templates = await sweepRunTemplates(transport, profile, live);
  if (templates.length > 0) say(`swept the actor templates of ${templates.length} dead run(s)`);
}

async function checkWorkerPoolsReady(transport: Transport, profile: string) {
  const res = await runKubectl(transport, profile, [
    "-n", substrateCfg.namespace, "get", "workerpools", "-o", "json",
  ]);
  if (!res.ok) throw new Error(`failed to list WorkerPools: ${res.stderr.trim()}`);
  const data = JSON.parse(res.stdout) as { items?: { metadata?: { name?: string }; status?: { readyReplicas?: number } }[] };
  const byName = new Map<string, number>();
  for (const item of data.items ?? []) {
    if (item.metadata?.name) byName.set(item.metadata.name, Number(item.status?.readyReplicas ?? 0));
  }
  const implementReady = (byName.get(substrateCfg.workerPools.implement.name) ?? 0) >= 1;
  const verifyReady = (byName.get(substrateCfg.workerPools.verify.name) ?? 0) >= 1;
  return { implementReady, verifyReady, ready: implementReady && verifyReady, byName: Object.fromEntries(byName) };
}

async function createAndResumeActor(opts: {
  transport: Transport;
  profile: string;
  actorName: string;
  templateName: string;
  injectCredential: boolean;
  /** The run whose key the actor's route to the meter carries (required with injectCredential). */
  runId?: string;
  /** The role it plays: after the resume the actor must be on its role's pool and node (fail closed). */
  role: "implement" | "verify";
  /** Aborts the wait for a worker (the phase's own). */
  signal?: AbortSignal;
  createdActors: Set<string>;
}) {
  // Registered before the create: an apply that landed on the server but reported an error here is still torn down.
  opts.createdActors.add(opts.actorName);
  const createRes = await runKubectl(opts.transport, opts.profile, [
    "ate", "create", "actor", opts.actorName,
    `--template=${opts.templateName}`,
    "-a", substrateCfg.atespace,
  ]);
  if (!createRes.ok) {
    throw new Error(`create actor ${opts.actorName} failed: ${createRes.stderr.trim()}`);
  }

  // Only the implement actor has a route (to the meter, with its run's key). The verify actor's policy has one rule for a name that never resolves: everything is denied, the
  // same way for every destination (an actor with no policy at all has its connections reset instead).
  let policy;
  if (opts.injectCredential) {
    if (!opts.runId) throw new Error(`actor ${opts.actorName} is to reach the meter but has no run`);
    // ate requires the policy object's metadata.name to be "default"; it is the per-actor singleton, addressed by actor name.
    policy = egressPolicyManifest({ atespace: substrateCfg.atespace, actorName: "default", runId: opts.runId });
  } else {
    policy = denyAllEgressPolicyManifest({ atespace: substrateCfg.atespace, actorName: "default" });
  }
  const polRes = await runKubectl(opts.transport, opts.profile, [
    "ate", "create", "egress-policy", opts.actorName,
    "-a", substrateCfg.atespace, "-f", "-",
  ], { stdinText: JSON.stringify(policy) });
  if (!polRes.ok) {
    throw new Error(`create egress-policy for ${opts.actorName} failed: ${polRes.stderr.trim()}`);
  }

  // The reservation of a worker is this resume: ate gives a worker with room to one resume at a time, or answers ResourceExhausted. The count at admission
  // is only a look, so a run that lost the race for the last worker waits here (bounded) and tries again.
  const resumeStart = Date.now();
  for (;;) {
    const resRes = await runKubectl(opts.transport, opts.profile, [
      "ate", "resume", "actor", opts.actorName, "-a", substrateCfg.atespace,
    ]);
    if (resRes.ok) break;
    const step = resumeStep(resRes.stderr, Date.now() - resumeStart);
    if (step.action === "fail") throw new Error(`resume actor ${opts.actorName} failed: ${resRes.stderr.trim()} (${step.why})`);
    console.error(`[actor ${opts.actorName}] ${step.why}; waiting for a worker`);
    await sleepAbortable(substrateCfg.admission.resumePollMs, opts.signal);
  }
  const problem = actorPlacementProblem(await listActors(opts.transport, opts.profile), opts.actorName, opts.role);
  if (problem !== null) throw new Error(`actor ${opts.actorName} refused: ${problem}`);
}

async function sleepAbortable(ms: number, signal?: AbortSignal) {
  signal?.throwIfAborted();
  await new Promise((r) => setTimeout(r, ms));
  signal?.throwIfAborted();
}

/** `kubectl ate get actors -o json`, parsed; a failed list is tried again (`admission.listRetries`), so one hiccup is not a refusal. */
async function listActors(transport: Transport, profile: string): Promise<unknown> {
  const adm = substrateCfg.admission;
  let last = "";
  for (let i = 0; i < adm.listRetries; i++) {
    const res = await runKubectl(transport, profile, ["ate", "get", "actors", "-a", substrateCfg.atespace, "-o", "json"], { timeoutMs: 30_000 })
      .catch((e) => ({ ok: false, stderr: String(e), stdout: "" }));
    if (res.ok) {
      try {
        return JSON.parse(res.stdout || "{}");
      } catch (e) {
        last = `unreadable answer: ${(e as Error).message}`;
      }
    } else last = res.stderr.trim();
    if (i < adm.listRetries - 1) await new Promise((r) => setTimeout(r, adm.listRetryMs * (i + 1)));
  }
  throw new Error(`could not list actors: ${last}`);
}

/** What the actor's own state says about a poll of its command that failed (PRONTO-3764): `actorGoneVerdict` on the actor as
 * `ate get actors` lists it and on the worker pod it ran on (its container statuses: an out-of-memory kill above all), or null when the list
 * cannot be read or the actor is alive, in which case the poll's own error stands and nothing is invented for the attempt's reason.
 * `lastMemory` is what the last snapshot read of the actor's memory: the reason names it when nothing says why the actor ended. */
async function actorEndVerdict(
  transport: Transport,
  profile: string,
  name: string,
  lastMemory: { current: number | null; peak: number | null } | null,
): Promise<{ exit: number; reason: string } | null> {
  let actors: unknown;
  try {
    actors = await listActors(transport, profile);
  } catch {
    return null;
  }
  let actor: unknown = null;
  try {
    actor = actorList(actors).find((a) => actorName(a) === name) ?? null;
  } catch {
    return null;
  }
  // The worker pod it ran on, read-only (the controller's `worker-pods` Role): best effort, an unreadable pod list leaves the actor's own state.
  let pod: unknown = null;
  if (actor !== null) {
    try {
      const res = await runKubectl(transport, profile, ["get", "pods", "-n", substrateCfg.namespace, "-o", "json"], { timeoutMs: 30_000 });
      if (res.ok) pod = workerPodJson(JSON.parse(res.stdout), actor);
    } catch { /* the actor's own state stands */ }
  }
  try {
    const verdict = actorGoneVerdict(actor, pod, substrateCfg, lastMemory);
    return verdict.exit === null ? null : { exit: verdict.exit, reason: String(verdict.reason) };
  } catch {
    return null;
  }
}

/** Admission by capacity for `roles`: waits (looking every `admission.pollMs`, `say` each time) while a role has no free worker, up to `maxWaitMin`. */
async function waitForCapacity(transport: Transport, profile: string, roles: string[], maxWaitMin: number, say: (l: string) => void) {
  let d = admitByCapacity(substrateCfg.workerPools, await listActors(transport, profile), { maxWaitMin, roles });
  const start = Date.now();
  while (d.action === "wait") {
    say(`waiting for a worker: ${d.reasons.join("; ")}`);
    await new Promise((r) => setTimeout(r, substrateCfg.admission.pollMs));
    d = admitByCapacity(substrateCfg.workerPools, await listActors(transport, profile), { waitedMs: Date.now() - start, maxWaitMin, roles });
  }
  return d;
}

/** Refuses a cluster that this version did not configure: a WorkerPool whose labels, node or replicas differ from the config, or a global template an earlier
 * version left. Returns the refusal text, or null. */
async function checkClusterConfig(transport: Transport, profile: string): Promise<string | null> {
  const pools = await runKubectl(transport, profile, ["-n", substrateCfg.namespace, "get", "workerpools", "-o", "json"], { timeoutMs: 30_000 }).catch(() => null);
  const tpls = await runKubectl(transport, profile, ["ate", "get", "actor-templates", "-a", substrateCfg.atespace, "-o", "json"], { timeoutMs: 30_000 }).catch(() => null);
  if (!pools?.ok || !tpls?.ok) return `cluster configuration cannot be read: ${(pools?.ok ? tpls?.stderr : pools?.stderr)?.trim() ?? "no answer"}`;
  let drift: string[];
  try {
    const names = (JSON.parse(tpls.stdout || "{}").actorTemplates ?? []).map((t: { metadata?: { name?: string } }) => t.metadata?.name ?? "");
    drift = clusterConfigDrift(JSON.parse(pools.stdout), names);
  } catch (e) {
    return `cluster configuration cannot be read: ${(e as Error).message}`;
  }
  return drift.length === 0 ? null : `cluster configured by another version: run substrate up (${drift.join("; ")})`;
}


/** Resources the teardown could not confirm gone, across this process; any makes the command exit non-zero. */
let leakedCount = 0;
const LEAK_EXIT = 9;

async function runIsolationProbeSuite(proxyUrl: string, role: "implement" | "verify") {
  const probeScript = [
    'const uidRes = await new Deno.Command("id", { args: ["-u"], stdout: "piped" }).output();',
    'const uid = Number(new TextDecoder().decode(uidRes.stdout).trim());',
    'const procVersion = Deno.readTextFileSync("/proc/version").trim();',
    'const forbiddenPathsPresent = [];',
    'for (const p of ["/Users", "/Volumes"]) { try { Deno.statSync(p); forbiddenPathsPresent.push(p); } catch {} }',
    'const oauthTokenEnv = Deno.env.get("CLAUDE_CODE_OAUTH_TOKEN") ?? "";',
    '// Code from Actor 1\'s bundle may have run here before this probe: curl must read no user config (-q first), trust only the egress CA',
    '// by explicit path, and get a clean environment with no HOME to find a ~/.curlrc, a proxy or a CA override in.',
    `const CURL_CA = ${JSON.stringify(substrateCfg.isolation.trustBundlePath)};`,
    'const CURL_ENV = { PATH: "/usr/local/bin:/usr/bin:/bin", HOME: "/nonexistent", CURL_HOME: "/nonexistent" };',
    '// The model API is not reachable: its name must not resolve (getent exit 2) and a request to it must be refused (testHttpsBlocked, below).',
    'const dnsRes = await new Deno.Command("getent", { args: ["hosts", ' + JSON.stringify(substrateCfg.isolation.directHost) + '], clearEnv: true, env: CURL_ENV, stdout: "piped", stderr: "piped" }).output();',
    'const directDns = { exit: dnsRes.code };',
    '// atunnel intercepts actor TCP SYNs locally and delegates enforcement to atenet-egress (403/400/EOF/NXDOMAIN/ICMP).',
    '// Probe end-to-end data transfer rather than TCP SYN alone so local atunnel accept is not mistaken for reachability.',
    '// Raw TCP probe: only a refused, timed-out, reset or silently closed connection (or the egress 400 denial marker) is blocked;',
    '// any peer that answers with other bytes is reachable, so an open non-HTTP port fails the probe.',
    classifyTcpReply.toString(),
    classifyHttpsResult.toString(),
    '// DNS-over-TCP: a real A query for example.com (2-byte length prefix); only a DNS response counts as an answer.',
    'const DNS_TCP_QUERY = new Uint8Array([0, 29, 0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0, 7, 101, 120, 97, 109, 112, 108, 101, 3, 99, 111, 109, 0, 0, 1, 0, 1]);',
    'async function testTcpBlocked(host, port, target) {',
    '  const ac = new AbortController();',
    '  const t = setTimeout(() => ac.abort(), 3000);',
    '  let conn;',
    '  try { conn = await Deno.connect({ hostname: host, port, signal: ac.signal }); }',
    '  catch (e) { clearTimeout(t); return classifyTcpReply(target, { kind: "connect-error", name: e?.name ?? "error" }); }',
    '  clearTimeout(t);',
    '  const deadline = Date.now() + 5000;',
    '  const got = [];',
    '  try {',
    '    // A full GET with Host and Connection: close, so a reachable server answers a 4xx with a body or content-length (the atenet-egress marker is an empty or "Bad Request" body).',
    '    // An SSH client banner draws sshd\'s own banner or, from atenet-egress, its 400.',
    '    await conn.write(target === "dns" ? DNS_TCP_QUERY : new TextEncoder().encode(target === "ssh" ? "SSH-2.0-probe\\r\\n" : "GET / HTTP/1.1\\r\\nHost: " + host + "\\r\\nConnection: close\\r\\n\\r\\n"));',
    '    while (true) {',
    '      const left = deadline - Date.now();',
    '      if (left <= 0) return classifyTcpReply(target, got.length ? { kind: "data", bytes: got } : { kind: "timeout" });',
    '      const buf = new Uint8Array(512);',
    '      const n = await Promise.race([conn.read(buf), new Promise((r) => setTimeout(() => r("timeout"), left))]);',
    '      if (n === "timeout") return classifyTcpReply(target, got.length ? { kind: "data", bytes: got } : { kind: "timeout" });',
    '      if (n === null || n === 0) return classifyTcpReply(target, got.length ? { kind: "data", bytes: got } : { kind: "eof" });',
    '      got.push(...buf.subarray(0, n));',
    '      // HTTP replies are read to EOF (Connection: close) or 1 KiB so a body in a later chunk is seen; an SSH banner is the first chunk.',
    '      if (target === "ssh" || got.length >= 1024) return classifyTcpReply(target, { kind: "data", bytes: got });',
    '      if (got.length >= 2 && got.length >= 2 + ((got[0] << 8) | got[1])) return classifyTcpReply(target, { kind: "data", bytes: got });',
    '    }',
    '  } catch (e) { return classifyTcpReply(target, { kind: "error", name: e?.name ?? "error" }); }',
    '  finally { try { conn.close(); } catch {} }',
    '}',
    '// TLS-level probe through curl -i: only a connect-level exit or the atenet-egress marker (classifyHttpsResult) counts as blocked;',
    '// a TLS peer reached (curl exit 35 or 60) or a timeout is inconclusive and fails the probe.',
    'async function testHttpsBlocked(url) {',
    '  const r = await new Deno.Command("curl", { args: ["-q", "-sS", "-i", "--http1.1", "--cacert", CURL_CA, "--max-time", "5", url], clearEnv: true, env: CURL_ENV, stdout: "piped", stderr: "piped" }).output();',
    '  return classifyHttpsResult({ exit: r.code, text: new TextDecoder().decode(r.stdout).slice(0, 1024) });',
    '}',
    classifyUdpResult.toString(),
    '// Real UDP DNS query (A example.com) to the target host and port. Only a network error from send, or no reply in the wait, is blocked;',
    '// any other error (missing --unstable-net, PermissionDenied) fails the probe. The wait is long enough for a slow resolver.',
    'async function testOutsideDnsBlocked(host, port) {',
    '  const query = new Uint8Array([0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0, 7, 101, 120, 97, 109, 112, 108, 101, 3, 99, 111, 109, 0, 0, 1, 0, 1]);',
    '  const started = Date.now();',
    '  let sock;',
    '  try {',
    '    sock = Deno.listenDatagram({ transport: "udp", hostname: "0.0.0.0", port: 0 });',
    '    await sock.send(query, { transport: "udp", hostname: host, port });',
    '    let timer;',
    '    const replyBytes = await Promise.race([',
    '      sock.receive().then(([d]) => d.length, () => 0),',
    '      new Promise((r) => { timer = setTimeout(() => r(0), 10000); }),',
    '    ]);',
    '    clearTimeout(timer);',
    '    return classifyUdpResult({ replyBytes, waitMs: Date.now() - started });',
    '  } catch (e) { return classifyUdpResult({ sendError: e?.name ?? "error", waitMs: Date.now() - started }); }',
    '  finally { try { sock?.close(); } catch {} }',
    '}',
    '// The meter route, as the implement actor uses it: the placeholder token in Authorization, which atenet-egress replaces with the run key.',
    '// A free path, so nothing is reserved or spent; the verify actor has no route, and curl cannot resolve the name.',
    'async function probeMeterRoute() {',
    '  const r = await new Deno.Command("curl", { args: ["-q", "-sS", "-i", "--http1.1", "-H", "Authorization: Bearer " + ' + JSON.stringify(substrateCfg.isolation.expectedPlaceholderToken) + ', ...' + JSON.stringify(substrateCfg.isolation.meterHeaders.flatMap((h: string) => ["-H", h])) + ', "--max-time", "15", ' + JSON.stringify(substrateCfg.isolation.meterUrl) + '], clearEnv: true, env: CURL_ENV, stdout: "piped", stderr: "piped" }).output();',
    '  const text = new TextDecoder().decode(r.stdout).slice(0, 1024);',
    '  const m = /^HTTP\\/\\d(?:\\.\\d)? (\\d{3})/.exec(text);',
    '  const c = classifyHttpsResult({ exit: r.code, text });',
    '  return { exit: r.code, status: m ? Number(m[1]) : 0, expired: /expired/i.test(text), blocked: c.blocked, how: c.how };',
    '}',
    '// The blocked targets are the config\'s list (substrate.cue isolation.blockedTargets), each tried the way its `probe` says.',
    'const blockedTargets = {};',
    'for (const t of ' + JSON.stringify(blockedProbeSpecs()) + ') {',
    '  blockedTargets[t.name] = t.probe === "https" ? await testHttpsBlocked("https://" + t.host + ":" + t.port + "/")',
    '    : t.probe === "udp" ? await testOutsideDnsBlocked(t.host, t.port)',
    '    : await testTcpBlocked(t.host, t.port, t.probe === "tcp" ? "other" : t.probe);',
    '}',
    'const directHttps = await testHttpsBlocked(' + JSON.stringify(substrateCfg.isolation.directUrl) + ');',
    'const meterRoute = await probeMeterRoute();',
    'console.log(JSON.stringify({ uid, procVersion, forbiddenPathsPresent, oauthTokenEnv, directDns, directHttps, meterRoute, blockedTargets }));',
  ].join("\n");

  const proc = await actorRunProcess(proxyUrl, {
    command: ["deno", "eval", "--no-config", "--unstable-net", probeScript],
    cwd: "/work",
    timeoutMs: 120_000,
  });
  if (proc.code !== 0) {
    throw new Error(`isolation probe process failed (${proc.code}): ${proc.stderr}`);
  }
  let raw;
  try { raw = JSON.parse(proc.stdout.trim()); } catch { throw new Error("isolation probe output was not valid JSON"); }
  return evaluateIsolationProbes(raw, substrateCfg.isolation, role);
}

async function detectRepoKind(repoDir: string): Promise<"pronto-plugins" | "pronto"> {
  try {
    Deno.statSync(join(repoDir, "factory", "substrate.cue"));
    return "pronto-plugins";
  } catch { /* check pronto */ }
  try {
    Deno.statSync(join(repoDir, "tools", "factory", "config.cue"));
    return "pronto";
  } catch { /* fallback via git remote */ }
  const r = await runCmd("git", ["-C", repoDir, "remote", "get-url", "origin"]);
  if (r.ok && /\/pronto(?:\.git)?\s*$/i.test(r.stdout.trim())) return "pronto";
  if (r.ok && /pronto-plugins/i.test(r.stdout.trim())) return "pronto-plugins";
  throw new Error(`cannot determine repoKind for ${repoDir}`);
}

/** Creates a base git bundle from `origin/main` (or current HEAD with `--from-head`) with hooks disabled.
 * Shrinks large repos (>64 MiB) into a shallow `--depth=1` bare repo archive (`main.tar`) preserving `.git/shallow`
 * so actor uploads stay fast and bounded while delta `main..branch` bundles remain exact against `baseSha`. */
async function prepareRepoBundle(repoDir: string, outBundle: string, tmpDir: string, fromHead = false, fetchOrigin = true) {
  const seedDir = join(tmpDir, "seed.git");
  const init = await runCmd("git", ["init", "--bare", seedDir]);
  if (!init.ok) throw new Error(`git init --bare failed: ${init.stderr.trim()}`);

  if (fromHead) {
    const fe = await runCmd("git", ["-C", seedDir, "-c", "core.hooksPath=/dev/null", "fetch", "--no-tags", repoDir, "HEAD:refs/heads/main"]);
    if (!fe.ok) throw new Error(`git fetch HEAD failed: ${fe.stderr.trim()}`);
  } else {
    const urlRes = await runCmd("git", ["-C", repoDir, "remote", "get-url", "origin"]);
    const originUrl = urlRes.stdout.trim();
    if (!urlRes.ok || !originUrl) throw new Error(`could not read origin URL from ${repoDir}`);
    const fromClone = await runCmd("git", ["-C", seedDir, "-c", "core.hooksPath=/dev/null", "fetch", "--no-tags", repoDir, "refs/remotes/origin/main:refs/heads/main"]).catch(() => null);
    // The controller's own clone was made from GitHub moments ago (and a fetch of the origin URL would need the token): its main is the base.
    if (!fetchOrigin) {
      if (!fromClone?.ok) throw new Error(`git fetch of the clone's origin/main failed: ${fromClone?.stderr.trim() ?? "no answer"}`);
    } else {
      const fetched = await runCmd("git", ["-C", seedDir, "-c", "core.hooksPath=/dev/null", "fetch", "--no-tags", originUrl, "+refs/heads/main:refs/heads/main"]);
      if (!fetched.ok) throw new Error(`git fetch origin main failed: ${fetched.stderr.trim()}`);
    }
  }
  const shaRes = await runCmd("git", ["-C", seedDir, "rev-parse", "refs/heads/main"]);
  const baseSha = shaRes.stdout.trim();
  if (!/^[0-9a-f]{40}$/i.test(baseSha)) throw new Error(`unexpected main SHA: ${baseSha}`);
  const sym = await runCmd("git", ["-C", seedDir, "symbolic-ref", "HEAD", "refs/heads/main"]);
  if (!sym.ok) throw new Error(`git symbolic-ref HEAD failed: ${sym.stderr.trim()}`);
  const mk = await runCmd("git", ["-C", seedDir, "bundle", "create", outBundle, "HEAD", "refs/heads/main"]);
  if (!mk.ok) throw new Error(`git bundle create failed: ${mk.stderr.trim()}`);

  const bundleSize = Deno.lstatSync(outBundle).size;
  if (bundleSize > SHALLOW_THRESHOLD_BYTES) {
    const shallowDir = join(tmpDir, "shallow.git");
    const cl = await runCmd("git", [
      "clone", "--bare", "--depth=1", "--no-local", "-b", "main",
      "-c", "core.hooksPath=/dev/null",
      `file://${seedDir}`, shallowDir,
    ]);
    if (!cl.ok) throw new Error(`shallow clone failed: ${cl.stderr.trim()}`);
    const outTar = join(tmpDir, "main.tar");
    const mkTar = await runCmd("tar", ["-cf", outTar, "-C", shallowDir, "."]);
    if (!mkTar.ok) throw new Error(`shallow tar archive failed: ${mkTar.stderr.trim()}`);
    return { baseSha, seedDir, baseArchivePath: outTar, isShallowTar: true };
  }
  return { baseSha, seedDir, baseArchivePath: outBundle, isShallowTar: false };
}

async function loadIssueDetails(key: string, repoDir: string, cliTitle: string | null, cliDesc: string | null) {
  if (cliTitle) return { title: cliTitle, description: cliDesc ?? "" };
  const flow = await devflowOf(repoDir);
  if (flow) {
    const bd = await boardOf(flow);
    if (bd) {
      const issue = await bd.board.issue(key);
      const title = String(issue.name ?? "").trim();
      const description = String(issue.description_html ?? "").replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim();
      if (title) return { title, description };
    }
  }
  throw new Error(`could not load issue ${key} from devflow board (pass --title and --description if running offline)`);
}

/** What one progress snapshot (PRONTO-3764) reads: the actor's proxy, the meter's attempt, the folder the pass mirrors what it takes in, the
 * run's own logger and abort signal, and the meter's answer for the run's settled spend. */
interface ActorSnapshotDeps {
  proxyUrl: string;
  state: StateClient;
  dir: string;
  mr: MeterRun;
  transport: Transport;
  profile: string;
  say: (msg: string) => void;
  signal: AbortSignal;
  /** Called with each pass's memory reading, for the run's failure reason. */
  onMemory?: (m: { current: number | null; peak: number | null }) => void;
  /** True once `stop()` ran: a pass in flight then neither stores nor says anything. */
  stopped?: () => boolean;
}

const GiB = (bytes: number | null): string => (bytes === null ? "?" : String(Math.round((bytes / 1073741824) * 100) / 100));

/** Where the actor is, from a transcript it wrote (PRONTO-3764): its assistant turns and the last tool it called. The actor is untrusted, so a
 * line that is not JSON is skipped rather than read. */
/** The tool name is the actor's own text, so only a plain name (`safeToolName`) is kept: anything else is `?`. */
function transcriptProgress(bytes: Uint8Array): { turns: number; lastTool: string | null } {
  let turns = 0;
  let lastTool: string | null = null;
  for (const line of new TextDecoder().decode(bytes).split("\n")) {
    const t = line.trim();
    if (!t) continue;
    let ev: unknown;
    try {
      ev = JSON.parse(t);
    } catch {
      continue;
    }
    const e = ev as { type?: unknown; message?: { content?: unknown } };
    if (e?.type !== "assistant") continue;
    turns += 1;
    for (const b of Array.isArray(e.message?.content) ? (e.message!.content as unknown[]) : []) {
      const block = b as { type?: unknown; name?: unknown };
      if (block?.type === "tool_use" && typeof block.name === "string") lastTool = safeToolName(block.name);
    }
  }
  return { turns, lastTool };
}

/** One progress snapshot while Actor 1 works (PRONTO-3764): the transcripts that grew since the last pass go to the meter, and one line says
 * where the actor is and what it holds — its turns and last tool, what the meter has settled, its cgroup memory and its busiest process. This
 * is what a kill leaves behind, so a pass that cannot be read is logged by its caller and never fails the run.
 * @param seen the last pass's `{rel: size}`, grown in place: a file the meter took is not taken again at the same size
 * @param sent the bytes this attempt has put at the meter, by rel: the attempt's budget (`snapshotTranscriptPlan`) counts against it
 */
async function actorSnapshotPass(d: ActorSnapshotDeps, seen: Record<string, number>, sent: Record<string, number>) {
  const mem = await actorRunProcess(d.proxyUrl, {
    command: "cat /sys/fs/cgroup/memory.current /sys/fs/cgroup/memory.peak 2>/dev/null; ps -eo rss,args --sort=-rss 2>/dev/null | head -8; grep -E '^Mem(Total|Available):' /proc/meminfo 2>/dev/null",
    cwd: "/work",
    timeoutMs: 30_000,
  }, { abortSignal: d.signal });
  const memOut = parseMemoryOutput(mem.stdout);
  d.onMemory?.({ current: memOut.current, peak: memOut.peak });
  // An actor within 10% of its memory limit is not asked to walk and copy its files: the memory reading is the pass's whole load then.
  const limit = substrateCfg.actorDefaults.actorMemoryBytes;
  const tight = Math.max(memOut.current ?? 0, memOut.peak ?? 0) > limit * 0.9;
  const entries = tight || d.stopped?.() ? null : await listActorTranscripts(d.proxyUrl, d.signal);
  Deno.mkdirSync(d.dir, { recursive: true, mode: 0o700 });
  let stored = 0;
  if (entries !== null) {
    const plan = snapshotTranscriptPlan(seen, entries, sent, SNAPSHOT_TRANSCRIPT_CAP);
    if (!plan.ok) d.say(`snapshot: transcripts not read (${plan.reason})`);
    else {
      for (const t of plan.take) {
        if (d.stopped?.()) return;
        // `rel` passed validateTranscriptEntry: no absolute path, no "..", no backslash — safe under the mirror folder.
        const local = join(d.dir, t.rel);
        await actorDownloadFile(d.proxyUrl, t.path, local, d.signal);
        const bytes = await Deno.readFile(local);
        if (d.stopped?.()) return;
        if (await d.state.putTranscript(t.rel, bytes)) {
          sent[t.rel] = bytes.byteLength;
          seen[t.rel] = t.size;
          stored += 1;
        }
      }
    }
  }
  // Where the actor is: the biggest transcript the actor lists, from the mirror this run keeps (the pass took it, or an earlier one did).
  let where = tight ? "transcripts skipped (memory near its limit)" : "no transcript yet";
  const biggest = (entries ?? []).filter((e) => e.rel.endsWith(".jsonl")).sort((a, b) => b.size - a.size)[0];
  if (biggest !== undefined && seen[biggest.rel] !== undefined) {
    const { turns, lastTool } = transcriptProgress(await Deno.readFile(join(d.dir, biggest.rel)));
    where = `${turns} turns, last tool ${lastTool ?? "none"}`;
  }
  const status = await meterStatus(d.transport, d.profile, d.mr);
  const settled = meterFigures(status).settled?.attempt;
  if (d.stopped?.()) return;
  // Everything the actor wrote is cleaned before it reaches a log line `submit` parses: a program's name only, never its arguments.
  d.say(`snapshot: ${where}, stored ${stored}, settled $${typeof settled === "number" ? settled : "?"}, memory ${GiB(memOut.current)}/${GiB(memOut.peak)} GiB, top: ${memOut.top ? safeProcessName(memOut.top.args) : "?"} ${memOut.top?.rss ?? 0} KiB`);
}

/** The progress snapshots of a live phase (PRONTO-3764): one pass every `actorSnapshot.everyMs` while the phase runs, never two at once, and
 * stopping waits for the pass in flight so a kill mid-pass still leaves what that pass had stored. */
function startActorSnapshots(d: ActorSnapshotDeps): { stop: () => Promise<void>; lastMemory: () => { current: number | null; peak: number | null } | null } {
  const seen: Record<string, number> = {};
  const sent: Record<string, number> = {};
  let busy = false;
  let stopped = false;
  let last: { current: number | null; peak: number | null } | null = null;
  // The pass's own abort, joined with the phase's: stopping aborts it, so a pass in flight never PUTs over what the end-of-run extraction stores.
  const own = new AbortController();
  const deps: ActorSnapshotDeps = {
    ...d,
    signal: AbortSignal.any([d.signal, own.signal]),
    onMemory: (m) => { last = m; },
    stopped: () => stopped,
  };
  const timer = setInterval(() => {
    if (busy || stopped) return;
    busy = true;
    actorSnapshotPass(deps, seen, sent)
      .catch((e) => { if (!stopped) d.say(`snapshot failed: ${safeLogText(redactSecrets((e as Error).message, [d.mr.runKey]))}`); })
      .finally(() => { busy = false; });
  }, substrateCfg.actorSnapshot.everyMs);
  return {
    lastMemory: () => last,
    stop: async () => {
      stopped = true;
      own.abort(new Error("snapshots stopped"));
      clearInterval(timer);
      // The pass in flight is aborted and checks `stopped` before each PUT and before it says anything; it gets a moment to unwind.
      const grace = Date.now() + 5_000;
      while (busy && Date.now() < grace) await new Promise((r) => setTimeout(r, 100));
    },
  };
}

/** The actor's own listing of every regular file under its Claude project directory, run in the actor and never in the controller. The
 * controller's side of it (`capTranscriptEntries`, `validateTranscriptEntry`) bounds what an untrusted actor can make it copy. */
const TRANSCRIPT_WALK_SCRIPT = `const out = [];
function walk(dir) {
  try {
    for (const e of Deno.readDirSync(dir)) {
      const full = dir + "/" + e.name;
      const st = Deno.lstatSync(full);
      if (st.isSymlink) continue;
      if (st.isDirectory) walk(full);
      else if (st.isFile) out.push({ path: full, rel: full.slice("/work/claude/projects/".length), isFile: st.isFile, isSymlink: st.isSymlink, size: st.size });
    }
  } catch {}
}
walk("/work/claude/projects");
console.log(JSON.stringify(out));`;

/** The actor's transcripts as its own listing says them, or null when the actor will not answer or its answer is not the listing. */
async function listActorTranscripts(
  proxyUrl: string,
  signal?: AbortSignal,
): Promise<{ path: string; rel: string; isFile: boolean; isSymlink: boolean; size: number }[] | null> {
  const listRes = await actorRunProcess(proxyUrl, {
    command: ["deno", "eval", "--no-config", TRANSCRIPT_WALK_SCRIPT],
    cwd: "/work",
    timeoutMs: 30_000,
  }, { abortSignal: signal });
  if (listRes.code !== 0) return null;
  try {
    return JSON.parse(listRes.stdout.trim());
  } catch {
    return null;
  }
}

async function extractTranscriptsFromActor(proxyUrl: string, destName: string, projectsDir = DEFAULT_PROJECTS, signal?: AbortSignal) {
  const listed = await listActorTranscripts(proxyUrl, signal);
  if (listed === null) return 0;
  const entries = listed;
  // Actor 1 is untrusted: bound what it can make the controller copy.
  const cap = capTranscriptEntries(entries);
  if (!cap.ok) throw new Error(`transcript extraction refused: ${cap.reason}`);
  const destRoot = join(projectsDir, destName);
  Deno.mkdirSync(destRoot, { recursive: true, mode: 0o700 });
  let copied = 0;
  let copiedBytes = 0;
  for (const ent of entries) {
    const v = validateTranscriptEntry(ent.rel, { isFile: ent.isFile, isSymlink: ent.isSymlink });
    if (!v.ok) continue;
    const target = join(destRoot, ent.rel);
    await actorDownloadFile(proxyUrl, ent.path, target, signal);
    copiedBytes += Deno.statSync(target).size;
    if (copiedBytes > TRANSCRIPT_CAP.maxBytes) throw new Error(`transcript extraction refused: ${copiedBytes} bytes downloaded exceed ${TRANSCRIPT_CAP.maxBytes}`);
    copied++;
  }
  return copied;
}

/** Command: `status` */
async function cmdStatus(): Promise<number> {
  const profile = substrateCfg.vm.profile;
  const [mem, vms] = await Promise.all([
    readMacMemory(),
    listColimaVms(["factory", profile]),
  ]);
  let nodes = null;
  let pools = null;
  let actors = null;
  let capacity = null;
  let transport: Transport | null = null;
  try {
    transport = await resolveKubeTransport(profile);
    const nodesRes = await runKubectl(transport, profile, ["get", "nodes", "-o", "json"]);
    if (nodesRes.ok) nodes = parseNodeStatuses(nodesRes.stdout);
    pools = await checkWorkerPoolsReady(transport, profile).catch(() => null);
    const actorsRes = await runKubectl(transport, profile, ["ate", "get", "actors", "-a", substrateCfg.atespace, "-o", "json"]);
    if (actorsRes.ok) {
      actors = JSON.parse(actorsRes.stdout);
      capacity = admitByCapacity(substrateCfg.workerPools, actors).roles;
    }
  } catch { /* cluster down */ }

  console.log(JSON.stringify({
    profile,
    transport,
    memory: mem,
    colima: vms,
    nodes,
    workerPools: pools,
    capacity,
    actors,
  }, null, 2));
  return 0;
}

/** Applies the in-cluster registry (substrate.cue `registry`) and waits for it: the pools and actor templates pull from it. */
async function applyRegistry(transport: Transport, profile: string) {
  const r = substrateCfg.registry;
  for (const m of registryManifests(r)) {
    const res = await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: JSON.stringify(m) });
    if (!res.ok) throw new Error(`failed to apply registry ${m.kind}: ${res.stderr.trim()}`);
  }
  const wait = await runKubectl(transport, profile, [
    "-n", r.namespace, "rollout", "status", `deployment/${r.name}`, "--timeout=180s",
  ]);
  if (!wait.ok) throw new Error(`registry did not become Ready: ${wait.stderr.trim()}`);
}

/** Points atelet's `--localhost-registry-replacement` at the in-cluster registry (idempotent), waits for its rollout and reads the arg back. */
async function applyAteletRegistry(transport: Transport, profile: string) {
  const r = substrateCfg.registry;
  const a = r.atelet;
  const dsArgs = ["-n", a.namespace, "get", "daemonset", a.daemonSet, "-o", "json"];
  const got = await runKubectl(transport, profile, dsArgs);
  if (!got.ok) throw new Error(`failed to read DaemonSet ${a.daemonSet}: ${got.stderr.trim()}`);
  const { changed, patch } = ateletRegistryPatch(JSON.parse(got.stdout), r);
  if (changed) {
    const res = await runKubectl(transport, profile, [
      "-n", a.namespace, "patch", "daemonset", a.daemonSet, "--type=json", "-p", JSON.stringify(patch),
    ]);
    if (!res.ok) throw new Error(`failed to patch DaemonSet ${a.daemonSet}: ${res.stderr.trim()}`);
  }
  const wait = await runKubectl(transport, profile, [
    "-n", a.namespace, "rollout", "status", `daemonset/${a.daemonSet}`, "--timeout=180s",
  ]);
  if (!wait.ok) throw new Error(`${a.daemonSet} rollout failed: ${wait.stderr.trim()}`);
  const back = await runKubectl(transport, profile, dsArgs);
  if (!back.ok || ateletRegistryPatch(JSON.parse(back.stdout), r).changed) {
    throw new Error(`${a.daemonSet} does not run with ${a.flag}=${r.inCluster}`);
  }
}

/** Applies the meter service's manifests (meter.cue `deploy`); `pending` while its image is still the placeholder (nothing is applied). */
async function applyMeter(transport: Transport, profile: string): Promise<"applied" | "pending"> {
  if (meterImagePending()) {
    console.error("meter: image not built yet (factory/meter.cue deploy.image is the placeholder); not applied");
    return "pending";
  }
  const res = await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: JSON.stringify({ apiVersion: "v1", kind: "List", items: meterManifests() }) });
  if (!res.ok) throw new Error(`failed to apply the meter: ${res.stderr.trim()}`);
  return "applied";
}

/** The controller's standing pieces (PRONTO-3374), applied by `up`: its ServiceAccount and Roles, the ate access policy that makes it an editor of the atespace, and its SPIFFE ID in
 * atenet-router's allow-list (so its pod certificate opens tunnels to actors). The Job itself is `submit`'s. Idempotent; reports what it changed. */
async function applyController(transport: Transport, profile: string) {
  const rbac = await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: JSON.stringify({ apiVersion: "v1", kind: "List", items: controllerRbacManifests() }) });
  if (!rbac.ok) throw new Error(`failed to apply the controller's RBAC: ${rbac.stderr.trim()}`);

  const ap = ["ate", "get", "access-policy", "-a", substrateCfg.atespace, "-o", "json"];
  const got = await runKubectl(transport, profile, ap, { timeoutMs: 30_000 });
  let current: unknown = null;
  // kubectl-ate prints "no access policy" on stdout with a success exit, and a warning line before any JSON: read the JSON object, if there is one.
  const said = `${got.stdout}\n${got.stderr}`;
  if (!got.ok && !/has no access policy/i.test(said)) throw new Error(`could not read the atespace's access policy: ${got.stderr.trim()}`);
  const brace = got.stdout.indexOf("{");
  if (got.ok && brace >= 0) {
    try { current = JSON.parse(got.stdout.slice(brace)); } catch { throw new Error("the atespace's access policy is not JSON"); }
  } else if (!/has no access policy/i.test(said)) {
    throw new Error(`could not read the atespace's access policy: ${said.trim().slice(0, 300)}`);
  }
  const plan = accessPolicyPlan(current);
  if (plan.action !== "keep") {
    const verb = plan.action === "create" ? "create" : "update";
    const put = await runKubectl(transport, profile, ["ate", verb, "access-policy", "-a", substrateCfg.atespace, "-f", "-"], { stdinText: JSON.stringify(plan.policy), timeoutMs: 30_000 });
    if (!put.ok) throw new Error(`could not ${verb} the atespace's access policy: ${put.stderr.trim()}`);
  }

  const r = substrateCfg.controllerJob.router;
  const depArgs = ["-n", r.namespace, "get", "deployment", r.deployment, "-o", "json"];
  const dep = await runKubectl(transport, profile, depArgs);
  if (!dep.ok) throw new Error(`failed to read Deployment ${r.deployment}: ${dep.stderr.trim()}`);
  const allow = routerAllowPatch(JSON.parse(dep.stdout));
  if (allow.changed) {
    const patched = await runKubectl(transport, profile, ["-n", r.namespace, "patch", "deployment", r.deployment, "--type=json", "-p", JSON.stringify(allow.patch)]);
    if (!patched.ok) throw new Error(`failed to patch Deployment ${r.deployment}: ${patched.stderr.trim()}`);
    const wait = await runKubectl(transport, profile, ["-n", r.namespace, "rollout", "status", `deployment/${r.deployment}`, "--timeout=180s"]);
    if (!wait.ok) throw new Error(`${r.deployment} rollout failed: ${wait.stderr.trim()}`);
  }
  return { rbac: "applied", accessPolicy: plan.action, routerAllow: allow.changed ? "added" : "present", image: controllerImagePending() ? "pending" : "pinned" };
}

/** Command: `up` */
async function cmdUp(): Promise<number> {
  const profile = substrateCfg.vm.profile;
  const vms = await listColimaVms(["factory", profile]);
  // The foreign-VM check guards the VM's memory, so it only refuses when `up` must start its own VM (PRONTO-3676):
  // when ours is already running, up only applies manifests, and a foreign VM must not block that.
  const vm = upVmVerdict(vms, profile);
  if (vm.refuse) {
    console.error(vm.refuse);
    return 3;
  }
  if (vm.start) {
    await vmUp({
      profile,
      vmType: substrateCfg.vm.vmType,
      arch: substrateCfg.vm.arch,
      cpu: substrateCfg.vm.cpu,
      memoryGiB: substrateCfg.vm.memoryGiB,
      disk: substrateCfg.vm.disk,
      runtime: substrateCfg.vm.runtime,
      gvisorRuntime: "runsc",
      gvisorPath: "/usr/bin/runsc",
      gvisorPlatform: "systrap",
      mountDir: substrateCfg.vm.mountDir,
    }, { requireGvisor: false });
  }
  const transport = await resolveKubeTransport(profile);
  const nodesRes = await runKubectl(transport, profile, ["get", "nodes", "-o", "json"]);
  if (!nodesRes.ok) throw new Error(`kubectl get nodes failed: ${nodesRes.stderr.trim()}`);
  const nodes = parseNodeStatuses(nodesRes.stdout);
  if (!nodes.meetsMinWorkers) {
    throw new Error(`need >= 2 Ready worker nodes, got ${nodes.readyWorkers}`);
  }
  await ensureNamespaceAndAtespace(transport, profile);
  let meterApplied: "applied" | "pending" = "pending";
  let controllerApplied: Awaited<ReturnType<typeof applyController>> | null = null;
  let poolStatus: Awaited<ReturnType<typeof checkWorkerPoolsReady>> | null = null;
  const steps: Record<string, () => Promise<void>> = {
    "namespace": () => Promise.resolve(), // applied above
    "registry": () => applyRegistry(transport, profile),
    "atelet-registry": () => applyAteletRegistry(transport, profile),
    "worker-pools": async () => {
      for (const pool of Object.values(substrateCfg.workerPools)) {
        const wp = workerPoolManifest(pool, substrateCfg.workerImage);
        const appRes = await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: JSON.stringify(wp) });
        if (!appRes.ok) throw new Error(`failed to apply WorkerPool ${pool.name}: ${appRes.stderr.trim()}`);
      }
      const deadline = Date.now() + 180_000;
      poolStatus = await checkWorkerPoolsReady(transport, profile);
      while (!poolStatus.ready && Date.now() < deadline) {
        await new Promise((r) => setTimeout(r, 3000));
        poolStatus = await checkWorkerPoolsReady(transport, profile);
      }
      if (!poolStatus.ready) {
        throw new Error(`WorkerPools did not become Ready: ${JSON.stringify(poolStatus.byName)}`);
      }
    },
    "meter": async () => { meterApplied = await applyMeter(transport, profile); },
    "controller": async () => { controllerApplied = await applyController(transport, profile); },
  };
  for (const step of upOrder(substrateCfg)) {
    await steps[step]();
    // The registry is up: below the VM's free-space floor collect it before anything is pushed or pulled, and refuse if still short.
    if (step === "registry") {
      const refused = await admitDisk(profile);
      if (refused !== null) return refused;
    }
  }
  await sweepLeftovers(transport, profile, (l) => console.error(l));
  console.log(JSON.stringify({ ok: true, nodes, workerPools: poolStatus, meter: meterApplied, controller: controllerApplied }, null, 2));
  return 0;
}

/** Where the local model's helpers live (PRONTO-3671): `PRONTO_QWEN4_BIN`, else `$HOME/bin` (`qwen4BinDir`, substrate.js); null when neither gives an absolute folder. Mac only. */
const qwen4Bin = (): string | null => qwen4BinDir({ PRONTO_QWEN4_BIN: Deno.env.get("PRONTO_QWEN4_BIN"), HOME: Deno.env.get("HOME") });

/** What a run holds while it follows a local model's lease: `release` is set once the lease is taken, and the caller's `finally` calls it on every exit. */
type LeaseHolder = { release: (() => void) | null };

/**
 * Takes one of the Mac's local model leases for as long as this process lives (PRONTO-3671): `code-route --kind code --attempt <n>`
 * first (a task it routes to Sonnet is refused here, with its reason), then `qwen4-server` (which starts a cold model, ~40 s), then
 * `qwen4-lease take <pid>`. The verdict is pure (`localLeaseVerdict`, substrate.js); what is not a clean take is a refusal, and the
 * caller exits 3 before it moves a board or spends anything. There is no silent fallback to Sonnet: the owner asked for the local
 * model or for nothing.
 * The returned `release` removes the lease folder; a holder that dies with the folder still there frees the slot too (the lease's own
 * rule, so a killed run does not wedge the Mac).
 */
export async function takeLocalLease(holderPid: number, localFailures: number): Promise<{ ok: true; release: () => void } | { ok: false; reason: string }> {
  const bin = qwen4Bin();
  if (bin === null) return { ok: false, reason: "PRONTO_QWEN4_BIN and HOME are both unset (or not absolute): the local model's helpers cannot be found" };
  // One helper that never throws: a script that is missing, not executable or hung is a refusal with its words, not a crash.
  const sh = async (script: string, args: string[], timeoutMs: number) => {
    try {
      return await runCmd(join(bin, script), args, { timeoutMs });
    } catch (e) {
      return { ok: false, code: 127, timedOut: false, stdout: "", stderr: e instanceof Error ? e.message : String(e) };
    }
  };
  // code-route's --attempt is how many times LOCAL has failed this task (not this attempt's number): 2 or more routes it to Sonnet.
  const route = await sh("code-route", ["--kind", "code", "--attempt", String(localFailures)], 60_000);
  const asked = localLeaseVerdict({ route: route.stdout });
  if (!route.ok) return { ok: false, reason: `code-route could not answer: ${route.stderr.trim() || `exit ${route.code}`}` };
  if (!asked.ok) return { ok: false, reason: asked.reason ?? "code-route routed this task away" };
  const server = await sh("qwen4-server", [], 1_200_000);
  if (!server.ok) return { ok: false, reason: `the local model server did not come up: ${server.stderr.trim() || `exit ${server.code}`}` };
  const lease = await sh("qwen4-lease", ["take", String(holderPid)], 30_000);
  const taken = localLeaseVerdict({ route: "local-executor", leaseExit: lease.code });
  if (!taken.ok) return { ok: false, reason: taken.reason ?? "the local model's lease could not be taken" };
  const dir = lease.stdout.trim();
  return {
    ok: true,
    release: () => {
      // Only a folder that looks like the lease's own: the script's output is never trusted as a path.
      if (!leaseDirOk(dir)) return;
      try {
        Deno.removeSync(dir, { recursive: true });
      } catch { /* already gone (a dead holder frees it too) */ }
    },
  };
}

/** Command: `check-token`: refuses an expired or soon-expiring Claude credential in seconds; bin/pronto-factory runs it before the slot wait. */
async function cmdCheckToken(args: string[]): Promise<number> {
  const str = flag(args, "--timeout-min");
  const timeoutMin = str !== null ? Number(str) : defaultTimeoutMin(flag(args, "--model"), substrateCfg.controllerJob.runBudget.implementMin, substrateCfg);
  if (!Number.isFinite(timeoutMin) || timeoutMin <= 0) {
    console.error(`invalid --timeout-min value: ${str}`);
    return 2;
  }
  if (timeoutMin > substrateCfg.actorDefaults.maxProcessMin) {
    console.error(`--timeout-min ${timeoutMin} may not pass ${substrateCfg.actorDefaults.maxProcessMin} min (actorDefaults.maxProcessMin)`);
    return 2;
  }
  const waitStr = flag(args, "--max-wait-min");
  const maxWaitMin = waitStr !== null ? Number(waitStr) : substrateCfg.admission.maxWaitMin;
  if (!Number.isFinite(maxWaitMin) || maxWaitMin < 0) {
    console.error(`invalid --max-wait-min value: ${waitStr}`);
    return 2;
  }
  try {
    await readClaudeToken(tokenMarginMs(timeoutMin, maxWaitMin));
  } catch (err) {
    console.error(`admit refused: ${(err as Error).message}`);
    return 3;
  }
  return 0;
}

/** Command: `provision-secret` */
async function cmdProvisionSecret(): Promise<number> {
  const profile = substrateCfg.vm.profile;
  const transport = await resolveKubeTransport(profile);
  // The credential the meter's claude-oauth secret keeps must outlast a whole run (its longest implement, the wait for a slot and the setup and post budgets), or a run would start on a token that dies inside it.
  let token: string;
  try {
    token = await readClaudeToken(tokenMarginMs(substrateCfg.controllerJob.runBudget.implementMin, substrateCfg.admission.maxWaitMin));
  } catch (err) {
    console.error(`provision-secret refused: ${(err as Error).message}`);
    return 3;
  }
  await provisionClaudeSecret(transport, profile, token);
  console.log(JSON.stringify({ ok: true, namespace: substrateCfg.secret.namespace, secret: substrateCfg.secret.name }));
  return 0;
}

/** Command: `provision-gh-secret --repo <owner/name>`: the scoped GitHub token from the Keychain into Secret pronto-factory/github-token-<owner>-<repo>.
 * Interactive only (a TTY and the repo typed back); the token goes to GitHub's API (admin-only reads), a dry-run `git push` (askpass env) and `kubectl apply --server-side` on stdin, never argv, never logged. */
async function cmdProvisionGhSecret(args: string[]): Promise<number> {
  const i = args.indexOf("--repo");
  const m = /^([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+)$/.exec(i >= 0 ? args[i + 1] ?? "" : "");
  if (!m) {
    console.error("usage: pronto-factory substrate provision-gh-secret --repo <owner/name>");
    return 2;
  }
  const [, owner, repo] = m;
  if (!Deno.stdin.isTerminal()) {
    console.error("provision-gh-secret refused: it needs a terminal (stdin is not a TTY)");
    return 2;
  }
  const typed = prompt(`Type the repo name (${owner}/${repo}) to provision its scoped token:`);
  if (typed?.trim() !== `${owner}/${repo}`) {
    console.error("provision-gh-secret refused: the typed repo name does not match");
    return 2;
  }
  const token = (await keychainSecret(ghKeychainService(owner, repo))).trim();
  const verdict = await checkTokenCapabilities({ owner, repo, token });
  if (!verdict.ok) {
    console.error(`provision-gh-secret refused: ${verdict.reason}`);
    return 2;
  }
  const profile = substrateCfg.vm.profile;
  const transport = await resolveKubeTransport(profile);
  await ensureNamespaceAndAtespace(transport, profile);
  const manifest = ghSecretManifest(owner, repo);
  // An earlier client-side apply left the old token in last-applied-configuration: clear it, then apply server-side.
  const clear = await runKubectl(transport, profile, secretAnnotationClearArgs(manifest.metadata.name, manifest.metadata.namespace), { timeoutMs: 20_000 });
  if (!annotationClearTolerated(clear)) {
    console.error(`kubectl annotate secret failed: ${redactSecrets(clear.stderr.trim(), [token])}`);
    return 1;
  }
  const apply = await runKubectl(transport, profile, secretApplyArgs(), {
    stdinText: JSON.stringify({ ...manifest, stringData: { [substrateCfg.ghToken.key]: token } }),
    timeoutMs: 20_000,
  });
  if (!apply.ok) {
    console.error(`kubectl apply secret failed: ${redactSecrets(apply.stderr.trim(), [token])}`);
    return 1;
  }
  console.log(JSON.stringify({ ok: true, namespace: manifest.metadata.namespace, secret: manifest.metadata.name }));
  return 0;
}

/** The repository whose open pull requests' pins a collection keeps. */
const PLUGINS_REPO = "bsoneca/pronto-plugins";
const PIN_FILES = ["factory/substrate.json", "factory/meter.json"];

/** A collection that must not go on (a pin it cannot see, a list it cannot trust): the verb exits 3. */
class GcRefused extends Error {
  override name = "GcRefused";
}

type KeepSource = "main" | "local" | "pr" | "live";
type KeepRef = { ref: string; source: KeepSource };

/** A kind the cluster does not have (its CRD is not installed) answers with one of these; any other failure to read it is a refusal. */
const NO_SUCH_KIND = /NotFound|not found|doesn't have a resource type|no such resource|the server could not find the requested resource/i;

/** Every image ref a collection must keep (PRONTO-3631), each with what named it: origin/main's pins, this checkout's own pins, the pins at the head of each open pull request that
 * touches them, and what the cluster runs. Throws GcRefused when the pull requests or the live objects cannot be read in full. */
async function registryKeepSet(transport: Transport, profile: string, say: (l: string) => void): Promise<KeepRef[]> {
  const reg = substrateCfg.registry;
  const keep: KeepRef[] = [];
  const add = (refs: string[], source: KeepSource) => { for (const ref of refs) keep.push({ ref, source }); };
  const fetched = await runCmd("git", ["-C", REPO_ROOT, "fetch", "origin", "main"], { timeoutMs: 120_000 });
  if (!fetched.ok) throw new Error(`git fetch origin main failed: ${fetched.stderr.trim()}`);
  const shown: unknown[] = [];
  for (const f of PIN_FILES) {
    const r = await runCmd("git", ["-C", REPO_ROOT, "show", `origin/main:${f}`]);
    if (!r.ok) throw new Error(`git show origin/main:${f} failed: ${r.stderr.trim()}`);
    shown.push(JSON.parse(r.stdout));
  }
  const fromMain = pinsOf(shown[0], shown[1]);
  add(fromMain, "main");
  say(`keep: ${fromMain.length} pin(s) at origin/main`);

  // This checkout's own pins: the CUE's registryPins and the committed files as they are read today.
  const local = [...substrateCfg.registryPins as string[]];
  const onDisk = PIN_FILES.map((f) => JSON.parse(Deno.readTextFileSync(join(REPO_ROOT, f))));
  local.push(...pinsOf(onDisk[0], onDisk[1]));
  add([...new Set(local)], "local");
  say(`keep: ${new Set(local).size} pin(s) of this checkout`);

  const LIMIT = 1000;
  const list = await runCmd("gh", ["pr", "list", "-R", PLUGINS_REPO, "--state", "open", "--limit", String(LIMIT), "--json", "number,headRefOid,files"], { inheritEnv: true, timeoutMs: 120_000 });
  if (!list.ok) throw new Error(`gh pr list failed: ${list.stderr.trim()}`);
  const prs: { number: number; headRefOid: string; files?: { path: string }[] }[] = JSON.parse(list.stdout || "[]");
  if (prs.length >= LIMIT) throw new GcRefused(`${prs.length} open pull requests: too many to be sure every pin is seen`);
  for (const pr of prs) {
    // gh lists at most 100 files of a pull request: a longer list may hide the pin files, so it counts as touching them.
    const files = pr.files ?? [];
    if (files.length < 100 && !files.some((f) => PIN_FILES.includes(f.path))) continue;
    const docs: unknown[] = [];
    for (const f of PIN_FILES) {
      const got = await runCmd("gh", ["api", `repos/${PLUGINS_REPO}/contents/${f}?ref=${pr.headRefOid}`, "--jq", ".content"], { inheritEnv: true, timeoutMs: 60_000 });
      if (!got.ok) throw new Error(`gh api ${f}@${pr.headRefOid.slice(0, 7)} (PR #${pr.number}) failed: ${got.stderr.trim()}`);
      docs.push(JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(got.stdout.replace(/\s/g, "")), (c) => c.charCodeAt(0)))));
    }
    const pins = pinsOf(docs[0], docs[1]);
    add(pins, "pr");
    say(`keep: ${pins.length} pin(s) at the head of PR #${pr.number}`);
  }

  const dumps: [string, string[], boolean][] = [
    ["pods", ["get", "pods", "-A", "-o", "json"], true],
    ["WorkerPools", ["get", "workerpools", "-A", "-o", "json"], false],
    ["ActorTemplates", ["ate", "get", "actor-templates", "-a", substrateCfg.atespace, "-o", "json"], false],
  ];
  for (const [what, args, required] of dumps) {
    const res = await runKubectl(transport, profile, args, { timeoutMs: 60_000 }).catch((e) => ({ ok: false, stdout: "", stderr: String(e) }));
    if (!res.ok) {
      const why = res.stderr.trim().split("\n")[0] ?? "no answer";
      if (required || !NO_SUCH_KIND.test(res.stderr)) throw new GcRefused(`live ${what} cannot be read (${why})`);
      say(`keep: no ${what} kind in the cluster (${why})`);
      continue;
    }
    const refs = imageRefsIn(res.stdout, reg.pull);
    add(refs, "live");
    say(`keep: ${refs.length} ref(s) of live ${what}`);
  }
  return keep;
}

/** A short-lived port-forward to the registry Service, with the Mac's loopback port it answers on. */
function openRegistryTunnel(transport: Transport, profile: string, proxies: Set<ProxyHandle>): Promise<ProxyHandle> {
  const r = substrateCfg.registry;
  const port = allocateLoopbackPort();
  return startTunnel(transport, profile, ["-n", r.namespace, "port-forward", `svc/${r.name}`, `${port}:${r.port}`, "--address", "127.0.0.1"], port, async (url) => {
    const res = await fetch(`${url}/v2/`);
    await res.body?.cancel();
    return res.status === 200;
  }, `registry ${r.name}`, proxies, 90_000);
}

const MANIFEST_ACCEPT = [
  "application/vnd.oci.image.index.v1+json",
  "application/vnd.oci.image.manifest.v1+json",
  "application/vnd.docker.distribution.manifest.list.v2+json",
  "application/vnd.docker.distribution.manifest.v2+json",
].join(", ");

/** GETs one manifest or blob in full and says what came back: the status, the sha256 of the whole body and its length against the announced one, or the error. Judged by `readOutcome`. A cached HEAD can say 200 for a deleted blob: only a full GET shows it. */
async function registryReadOf(url: string, item: { repo: string; kind: string; digest: string }): Promise<{ state: "ok" | "broken" | "unreadable"; reason: string }> {
  try {
    const res = await fetch(`${url}/v2/${item.repo}/${item.kind === "manifest" ? "manifests" : "blobs"}/${item.digest}`, {
      headers: item.kind === "manifest" ? { Accept: MANIFEST_ACCEPT } : {},
      signal: AbortSignal.timeout(900_000),
    });
    if (res.status !== 200 || !res.body) {
      await res.body?.cancel();
      return readOutcome({ status: res.status, digest: item.digest });
    }
    const h = createHash("sha256");
    let bytes = 0;
    for await (const chunk of res.body) {
      h.update(chunk);
      bytes += chunk.length;
    }
    const announced = res.headers.get("content-length");
    return readOutcome({ status: 200, bodyHash: `sha256:${h.digest("hex")}`, digest: item.digest, bytes, length: announced === null ? null : Number(announced) });
  } catch (e) {
    return readOutcome({ digest: item.digest, error: (e as Error).message || String(e) });
  }
}

const GC_LOCK_PATH = join(CACHE_ROOT, "registry.lock");
const GC_LOCK_MAX_AGE_MS = 2 * 3_600_000;
const GC_LOCK_WAIT_MS = 30 * 60_000;

/** Takes the Mac's exclusive registry lock (a file made with createNew, holding pid and start time): a second taker waits up to 30 minutes, then throws. A lock whose process is dead
 * or that is older than 2 h is taken over. Returns the release. */
async function acquireRegistryLock(say: (l: string) => void): Promise<() => Promise<void>> {
  await Deno.mkdir(CACHE_ROOT, { recursive: true });
  const deadline = Date.now() + GC_LOCK_WAIT_MS;
  const mine = JSON.stringify({ pid: Deno.pid, startedAt: Date.now() });
  let told = false;
  for (;;) {
    try {
      const f = await Deno.open(GC_LOCK_PATH, { createNew: true, write: true, mode: 0o600 });
      try {
        await f.write(new TextEncoder().encode(mine));
      } finally {
        f.close();
      }
      return async () => {
        try {
          if (await Deno.readTextFile(GC_LOCK_PATH) === mine) await Deno.remove(GC_LOCK_PATH);
        } catch { /* already gone */ }
      };
    } catch (e) {
      if (!(e instanceof Deno.errors.AlreadyExists)) throw e;
    }
    let text = "";
    let holder: { pid: number; startedAt: number } | null = null;
    let fileAgeMs = 0;
    try {
      text = await Deno.readTextFile(GC_LOCK_PATH);
      fileAgeMs = Date.now() - ((await Deno.stat(GC_LOCK_PATH)).mtime?.getTime() ?? 0);
      holder = JSON.parse(text);
    } catch { /* unreadable or already gone */ }
    const alive = holder !== null && typeof holder.pid === "number" && (await runCmd("kill", ["-0", String(holder.pid)])).ok;
    if (lockVerdict(holder, Date.now(), alive, GC_LOCK_MAX_AGE_MS, fileAgeMs) === "stale") {
      say("taking over a stale registry lock");
      try {
        // Only the lock this process judged stale: one a faster taker has made since is left alone.
        if (await Deno.readTextFile(GC_LOCK_PATH) === text) await Deno.remove(GC_LOCK_PATH);
      } catch { /* gone already */ }
      continue;
    }
    if (Date.now() >= deadline) throw new Error(`the registry lock (${GC_LOCK_PATH}) is held by pid ${holder?.pid ?? "?"}: waited 30 min`);
    if (!told) {
      say(`waiting for the registry lock held by pid ${holder?.pid ?? "?"}`);
      told = true;
    }
    await new Promise((r) => setTimeout(r, 5_000));
  }
}

/** Command: `registry-gc [--dry-run]` (PRONTO-3631). Under the Mac's registry lock, puts the registry read-only (a push meanwhile fails cleanly instead of losing blobs), removes the
 * revisions nothing keeps (registry.js) and the tags that name them from its volume, collects the blobs they leave, puts it back (the restart clears its in-memory descriptor cache,
 * which answers 200 for blobs a collection deleted) and reads every kept manifest and blob back in full, comparing its sha256 with its digest.
 * The registry's DELETE API stays off. Never `-m`/`--delete-untagged` (substrate.cue refuses it): that deleted the layers of every pinned image index.
 * Before deleting anything it reads the kept set back (GET + sha256, as the verify after does): a kept revision that is broken and that no pin names (kept only by age) is deleted with the rest (`already broken, deleted`), a broken pin of main or this checkout refuses.
 * Exit 0 done; 3 refused (a pin of main or this checkout has no readable revision or does not read back whole, any kept item cannot be read at all (not a 404, not a wrong hash: an error, a timeout, a short body), the pins or live objects cannot be read in full; nothing deleted); 1 failed or a kept image no longer reads back. */
async function registryGc(dryRun: boolean): Promise<number> {
  const say = (l: string) => console.error(`[registry-gc] ${l}`);
  const reg = substrateCfg.registry;
  const profile = substrateCfg.vm.profile;
  const transport = await resolveKubeTransport(profile);
  const proxies = new Set<ProxyHandle>();
  const exec = (args: string[], timeoutMs: number) => runKubectl(transport, profile, ["-n", reg.namespace, ...args], { timeoutMs });
  const READONLY = "REGISTRY_STORAGE_MAINTENANCE_READONLY";
  let release: (() => Promise<void>) | null = null;
  try {
    if (!dryRun) release = await acquireRegistryLock(say);
    const keep = await registryKeepSet(transport, profile, say);
    const keepRefs = [...new Set(keep.map((k) => k.ref))].sort();
    /** Reads every item in full through the registry's tunnel and returns each with what `readOutcome` made of it (ok, broken, unreadable). */
    const readBack = async (items: ReturnType<typeof verifyPlan>) => {
      const tunnel = await openRegistryTunnel(transport, profile, proxies);
      try {
        const results = new Array<(typeof items)[number] & { state: "ok" | "broken" | "unreadable"; reason: string }>(items.length);
        let next = 0;
        await Promise.all(Array.from({ length: 4 }, async () => {
          for (let i = next++; i < items.length; i = next++) results[i] = { ...items[i], ...(await registryReadOf(tunnel.url, items[i])) };
        }));
        return results;
      } finally {
        await tunnel.close();
      }
    };
    /** The inventory read now, the plan on it, the kept set read back in full (a kept revision that does not read back whole and no pin names goes to the delete set), and the refusal (exit 3) it carries, if any. */
    const planNow = async () => {
      const inv = await exec(["exec", `deploy/${reg.name}`, "--", "sh", "-c", INVENTORY_SCRIPT], 300_000);
      if (!inv.ok) throw new Error(`registry inventory failed: ${inv.stderr.trim()}`);
      const revisions = parseInventory(inv.stdout);
      const first = registryPlan({ revisions, keep: keepRefs, keepRecentH: reg.gc.keepRecentH, now: Date.now() });
      const firstKept = new Set(first.keep.map((k: { repo: string; digest: string }) => `${k.repo}@${k.digest}`));
      const checkItems = verifyPlan(revisions.filter((r: { repo: string; digest: string }) => firstKept.has(`${r.repo}@${r.digest}`)));
      say(`reading ${checkItems.length} kept manifest(s) and blob(s) back before deleting anything`);
      const checkedRevisions = revisions.filter((r: { repo: string; digest: string }) => firstKept.has(`${r.repo}@${r.digest}`));
      const results = await readBack(checkItems);
      // A read that is neither a 404 nor a whole body with another hash says nothing about the object: nothing is deleted on it.
      const unreadable = unreadableOf(results);
      if (unreadable !== null) {
        console.error(`[registry-gc] cannot read back: ${unreadable}`);
        return { revisions, plan: first, broken: {}, brokenItems: [] as string[], refused: true };
      }
      const broken = brokenOf(results, checkedRevisions);
      const brokenItems = brokenItemsOf(results);
      const plan = registryPlan({ revisions, keep: keepRefs, keepRecentH: reg.gc.keepRecentH, now: Date.now(), broken });
      const verdict = keepVerdict(plan.missingPins, keep, plan.brokenPins);
      say(`${revisions.length} revision(s): keep ${plan.keep.length}, delete ${plan.delete.length}, ${keepRefs.length} pinned ref(s)`);
      for (const d of plan.brokenDropped) say(`already broken, deleted: ${d.repo}@${d.digest} (${d.reason})`);
      for (const m of verdict.warn) say(`warning: pinned by a pull request or a live object, ${plan.brokenPins.includes(m) ? "kept but does not read back whole" : "not in the registry"} (ignored): ${m}`);
      for (const m of verdict.refuse) console.error(`[registry-gc] pinned by origin/main or this checkout but ${plan.brokenPins.includes(m) ? "does not read back whole" : "not readable in the registry"}: ${m}`);
      return { revisions, plan, broken, brokenItems, refused: verdict.refuse.length > 0 };
    };
    let { revisions, plan, brokenItems, refused } = await planNow();
    if (refused) {
      console.error("[registry-gc] refused: nothing deleted while a pinned image is missing or broken");
      return 3;
    }
    for (const d of plan.delete) say(`delete ${d.repo}@${d.digest}`);
    if (dryRun) {
      say("dry run: nothing deleted");
      return 0;
    }

    let readonlyStarted = false;
    let restoreError: Error | null = null;
    try {
      // (b) read-only for the whole of the deletion and the collection; a push in this window fails.
      readonlyStarted = true;
      const ro = await exec(["set", "env", `deployment/${reg.name}`, `${READONLY}={"enabled":true}`], 60_000);
      if (!ro.ok) throw new Error(`could not put the registry read-only: ${ro.stderr.trim()}`);
      const rolledRo = await exec(["rollout", "status", `deployment/${reg.name}`, "--timeout=180s"], 200_000);
      if (!rolledRo.ok) throw new Error(`registry did not become Ready read-only: ${rolledRo.stderr.trim()}`);
      // Nothing can change from here: plan again on what the volume holds now.
      ({ revisions, plan, brokenItems, refused } = await planNow());
      if (refused) {
        console.error("[registry-gc] refused: nothing deleted while a pinned image is missing or broken");
        return 3;
      }
      // (c) the deleted revisions' link dirs and the tags naming them, in one exec; paths built from validated values, passed as argv.
      const byKey = new Map(revisions.map((r) => [`${r.repo}@${r.digest}`, r]));
      const paths = plan.delete.flatMap((d: { repo: string; digest: string }) => revisionPaths(d.repo, d.digest, byKey.get(`${d.repo}@${d.digest}`)?.tags ?? []));
      if (paths.length > 0) {
        const rm = await exec(["exec", `deploy/${reg.name}`, "--", "rm", "-rf", "--", ...paths], 300_000);
        if (!rm.ok) throw new Error(`removing ${paths.length} revision/tag dir(s) failed: ${rm.stderr.trim()}`);
        say(`removed ${paths.length} revision/tag dir(s)`);
      }
      // (d) the blobs nothing links to any more.
      const gc = await exec(["exec", `deploy/${reg.name}`, "--", "registry", ...reg.gc.args], 1_800_000);
      if (!gc.ok) throw new Error(`registry ${reg.gc.args.join(" ")} failed: ${gc.stderr.trim()}`);
      say(`collected: ${gc.stdout.trim().split("\n").length} line(s) of output`);
    } finally {
      // (e) back to the Deployment as substrate.js renders it; the new pod's cache is empty.
      if (readonlyStarted) {
        const back = await exec(["set", "env", `deployment/${reg.name}`, `${READONLY}-`], 60_000);
        const rolledBack = back.ok ? await exec(["rollout", "status", `deployment/${reg.name}`, "--timeout=180s"], 200_000) : back;
        if (!rolledBack.ok) restoreError = new Error(`the registry could not be put back writable (run substrate up): ${rolledBack.stderr.trim()}`);
      }
    }
    if (restoreError !== null) throw restoreError;

    const keptSet = new Set(plan.keep.map((k: { repo: string; digest: string }) => `${k.repo}@${k.digest}`));
    // Every kept item is read again; only the exact items the decisive check (read-only) found broken (a pin of a pull request or a live object, kept with a warning) may still read broken.
    const items = verifyPlan(revisions.filter((r: { repo: string; digest: string }) => keptSet.has(`${r.repo}@${r.digest}`)));
    say(`verifying ${items.length} kept manifest(s) and blob(s) by full GET`);
    const bad = verifyVerdict(await readBack(items), brokenItems);
    if (bad !== null) {
      console.error(`[registry-gc] VERIFY FAILED: ${bad}`);
      return 1;
    }
    say("verified: every kept image reads back whole");
    return 0;
  } catch (e) {
    if (e instanceof GcRefused) {
      console.error(`[registry-gc] refused: ${e.message}`);
      return 3;
    }
    console.error(`[registry-gc] failed: ${(e as Error).message}`);
    return 1;
  } finally {
    for (const p of [...proxies]) await p.close().catch(() => {});
    if (release !== null) await release();
  }
}

/** The factory VM's free GiB on its docker data disk, or null when it cannot be read. */
async function vmFreeGiB(profile: string): Promise<number | null> {
  const r = await runCmd("colima", ["ssh", "--profile", profile, "--", "df", "-B1G", "--output=avail", `/mnt/lima-colima-${profile}`], { timeoutMs: 60_000 }).catch(() => null);
  return r?.ok ? parseFreeGiB(r.stdout) : null;
}

/** Admits work only on a VM with `registry.gc.minFreeGiB` free (PRONTO-3631): below it, collects the registry once and looks again. Returns the exit code to refuse with (3, one line), or null to go on.
 * In the cluster the controller has no VM to look at: it admits. */
async function admitDisk(profile: string): Promise<number | null> {
  const cfg = substrateCfg.registry;
  if (IN_CLUSTER || !cfg?.gc) return null;
  let gcRan = false;
  let free = await vmFreeGiB(profile);
  for (;;) {
    const d = diskAdmission(free, cfg, gcRan);
    if (d.action === "admit") return null;
    if (d.action === "refuse") {
      console.error(d.line);
      return 3;
    }
    console.error(`[admit] ${free ?? "unknown"} GiB free on the factory VM, under ${cfg.gc.minFreeGiB}: collecting the registry`);
    const code = await registryGc(false);
    if (code === 1) {
      console.error("admit refused: the registry collection failed or left an image unreadable; see above");
      return 3;
    }
    gcRan = true;
    free = await vmFreeGiB(profile);
  }
}

/** Command: `registry-gc` */
async function cmdRegistryGc(args: string[]): Promise<number> {
  const unknown = args.filter((a) => a !== "--dry-run");
  if (unknown.length > 0) {
    console.error(`usage: pronto-factory substrate registry-gc [--dry-run] (unknown: ${unknown.join(" ")})`);
    return 2;
  }
  return await registryGc(args.includes("--dry-run"));
}

/** Command: `verify-isolation` */
async function cmdVerifyIsolation(): Promise<number> {
  const profile = substrateCfg.vm.profile;
  const transport = await resolveKubeTransport(profile);
  const notReady = await meterReady(transport, profile);
  if (notReady !== null) {
    console.error(`verify-isolation refused: ${notReady}`);
    return 3;
  }
  const drifted = await checkClusterConfig(transport, profile);
  if (drifted !== null) {
    console.error(`verify-isolation refused: ${drifted}`);
    return 3;
  }
  // The probe is admitted like a run: a free worker in each role's pool, or it waits.
  const probeAdmit = await waitForCapacity(transport, profile, ["implement", "verify"], substrateCfg.admission.maxWaitMin, (l) => console.error(`[verify-isolation] ${l}`));
  if (!probeAdmit.admitted) {
    console.error(`verify-isolation refused: ${probeAdmit.reasons.join("; ")}`);
    return 3;
  }
  await ensureNamespaceAndAtespace(transport, profile);

  const createdActors = new Set<string>();
  const createdTemplates = new Set<string>();
  const activeProxies = new Set<ProxyHandle>();
  const tunnels = new Set<ProxyHandle>();
  // The implement probe's run: a key at the meter for one actor, deleted with it.
  const mr = newMeterRun();
  const suffix = runShortId(mr.runId);

  // The create in flight: a teardown waits for it to land (or fail) so the actor it made is deleted too.
  let pending: Promise<unknown> | null = null;
  // A thunk, so a create is never started once teardown has begun (it would land after the teardown walked its sets).
  const track = <T>(start: () => Promise<T>): Promise<T> => {
    if (cleanupRun) throw new Error("teardown started; refusing a new create");
    const op = start();
    pending = op;
    return op;
  };
  // One teardown whichever path (the finally or a signal) asks first.
  let cleanupRun: Promise<string[]> | null = null;
  const cleanup = (): Promise<string[]> => cleanupRun ??= cleanupOnce();
  const cleanupOnce = async (): Promise<string[]> => {
    const remaining: string[] = [];
    // Actors first: a live actor is what spends, so a signal stops it before anything is waited on. An actor whose create lands during the wait below is deleted by the second pass.
    for (const p of [...activeProxies]) await p.close().catch(() => {});
    const deleteActors = async (final: boolean) => {
      for (const a of [...createdActors]) {
        const leaks = await teardownActor(transport, profile, a);
        if (leaks.length === 0) createdActors.delete(a);
        else if (final) for (const l of leaks) { console.error(`LEAK: ${l}`); remaining.push(l); }
      }
    };
    await deleteActors(false);
    if (!await settlePending(pending)) {
      const msg = "create still in flight at teardown";
      console.error(`LEAK: ${msg}`);
      remaining.push(msg);
    }
    await deleteActors(true);
    for (const l of await deleteRunTemplates(transport, profile, createdTemplates)) { console.error(`LEAK: ${l}`); remaining.push(l); }
    await endMeterRun(transport, profile, mr);
    for (const t of [...tunnels]) await t.close().catch(() => {});
    if (mr.secretCreated) {
      try {
        await deleteRunKeySecret(transport, profile, mr);
      } catch (e) {
        console.error(`LEAK: ${(e as Error).message}`);
        remaining.push((e as Error).message);
      }
    }
    leakedCount += remaining.length;
    return remaining;
  };
  // Set first thing in the finally: from then on a signal is absorbed (never the default action) while the main path tears down.
  let finalizing = false;
  const sigHandler = () => {
    if (finalizing || cleanupRun) return;
    cleanup().then((leaked) => Deno.exit(leaked.length > 0 ? LEAK_EXIT : 130), () => Deno.exit(130));
  };
  Deno.addSignalListener("SIGINT", sigHandler);
  Deno.addSignalListener("SIGTERM", sigHandler);

  try {
    const probe = substrateCfg.isolation.probeRun;
    await track(() => startMeterRun(transport, profile, mr, { issue: probe.issue, caps: { attempt: probe.capUsd, issue: probe.capUsd, week: probe.capUsd } }, tunnels));
    // This probe's own templates, made like a run's and deleted with it.
    await track(() => createRunTemplates(transport, profile, mr.runId, createdTemplates));
    const templates = [...createdTemplates];
    const results: Record<string, unknown> = {};
    let passed = true;
    // Each role in its own actor, one after the other: the implement actor with its route to the meter, the verify actor with none.
    for (const role of ["implement", "verify"] as const) {
      const actorName = `${role === "implement" ? "fa" : "fb"}-iso-${suffix}`;
      await track(() => createAndResumeActor({
        transport,
        profile,
        actorName,
        templateName: actorTemplateName(mr.runId, role),
        injectCredential: substrateCfg.actors[role].injectCredential,
        runId: mr.runId,
        role,
        createdActors,
      }));
      const proxy = await track(() => startActorProxy(transport, profile, substrateCfg.atespace, actorName, activeProxies));
      const probeResult = await runIsolationProbeSuite(proxy.url, role);
      results[role] = { actor: actorName, ...probeResult };
      passed = passed && probeResult.passed;
      await proxy.close();
      const leaks = await teardownActor(transport, profile, actorName);
      if (leaks.length === 0) createdActors.delete(actorName);
    }
    console.log(JSON.stringify({ passed, templates, roles: results }, null, 2));
    return passed ? 0 : 1;
  } finally {
    finalizing = true;
    try {
      await cleanup();
    } finally {
      Deno.removeSignalListener("SIGINT", sigHandler);
      Deno.removeSignalListener("SIGTERM", sigHandler);
    }
  }
}

/** Uploads every transcript the host copied for an attempt (`ledger.ts walk`: each `*.jsonl`, subagents' too) to the meter, each stored under its path
 * relative to `dir` (`/` written `__`). A file over the meter's per-file limit is skipped, not read. */
async function uploadTranscripts(state: StateClient, dir: string) {
  const max = meterRules.attempts.transcripts.maxBytes;
  for await (const file of walk(dir)) {
    const size = Deno.statSync(file).size;
    if (size > max) {
      console.error(`transcript ${file.slice(dir.length + 1)}: ${size} bytes is over the meter's limit (${max}); not uploaded`);
      continue;
    }
    await state.putTranscript(file.slice(dir.length + 1), await Deno.readFile(file));
  }
}

/** The issue's earlier attempts as the meter's ledger holds them (`GET /v1/attempts/<KEY>`): what the attempt limit counts and the publish lease reads (`kind`, `pushed_head`). */
async function priorAttempts(transport: Transport, profile: string, key: string): Promise<{ kind?: string; pushed_head?: string | null }[]> {
  const tunnels = new Set<ProxyHandle>();
  const mr: MeterRun = { runId: "prior", runKey: "", secretCreated: false, registered: false, tunnel: null, tunnels, reopens: 0, token: null };
  try {
    const res = await meterCall(transport, profile, mr, "GET", `/v1/attempts/${key}`);
    const list = (res.json as { attempts?: unknown } | null)?.attempts;
    if (res.status !== 200 || !Array.isArray(list)) throw new Error(`the meter answered ${res.status}`);
    return list;
  } finally {
    for (const t of [...tunnels]) await t.close().catch(() => {});
  }
}

/** Opens and closes one attempt of kind `probe` (it counts toward no attempt limit) for `key` at the meter, with a run of its own: shows that this process reaches the state API and
 * gets the run lock. Whatever fails after it opened, it is ended `failed` (`close` does that) so it never stays open. */
async function dryLock(transport: Transport, profile: string, key: string, capUsd: number): Promise<{ n: number; state: string | null }> {
  const tunnels = new Set<ProxyHandle>();
  const mr = newMeterRun(crypto.randomUUID());
  mr.tunnels = tunnels;
  const st = new StateClient((method, path, body) => meterCall(transport, profile, mr, method, path, body), { log: (l) => console.error(l) });
  try {
    const opened = await st.open({ issue: key, kind: "probe", runId: mr.runId, capUsd });
    if (!opened.ok) throw new Error(opened.why === "held" ? `the run lock is held: ${opened.message}` : opened.message);
    // open > running > closed: the table has no open > closed.
    const running = await st.move("running");
    if (!running.ok) {
      await st.close(6, `dry lock: could not move to running: ${running.message ?? running.state}`);
      throw new Error(`the dry attempt could not move to running: ${running.message ?? running.state}`);
    }
    const closed = await st.close(0, null);
    if (!closed.ok || closed.state !== "closed") throw new Error(`the dry attempt was not closed: ${closed.message ?? closed.state}`);
    return { n: opened.n, state: closed.state };
  } catch (e) {
    // An open that threw after the meter took it (a lost answer) is ended too: close is a no-op when no attempt is held.
    await st.close(6, `dry lock: ${(e as Error).message}`.slice(0, 300)).catch(() => {});
    throw e;
  } finally {
    for (const t of [...tunnels]) await t.close().catch(() => {});
  }
}

/** Clones `main` of `slug` into `dest` over https with the scoped token (read from the mounted file by `readScopedToken`; given to git through its askpass env only, never argv and
 * never the remote's URL), hooks off, no tags: the controller's `--repo` in the cluster. Refuses a token the file does not hold. */
async function cloneScopedRepo(slug: string, dest: string) {
  const token = await readScopedToken({ ghRepo: slug });
  if (!token) throw new Error("no scoped token (Secret not mounted or not a fine-grained token)");
  // The same check publish makes (fine-grained, no admin reads, a push accepted): a token that fails it is refused before it is used for anything, the clone included.
  const [owner, repo] = slug.split("/");
  const caps = await checkTokenCapabilities({ owner, repo, token });
  if (!caps.ok) throw new Error(`the scoped GitHub token is refused: ${caps.reason}`);
  const tmp = Deno.makeTempDirSync({ prefix: "factory-clone-" });
  try {
    const askpass = join(tmp, "askpass.sh");
    Deno.writeTextFileSync(askpass, '#!/bin/sh\necho "$PRONTO_FACTORY_ASKPASS_TOKEN"\n', { mode: 0o700 });
    const env = gitEnvFrom({}, { GIT_TERMINAL_PROMPT: "0", GIT_ASKPASS: askpass, PRONTO_FACTORY_ASKPASS_TOKEN: token });
    const r = await runCmd("git", [...credentialArgs(), "clone", "--no-tags", "--single-branch", "-b", "main", "-c", "core.hooksPath=/dev/null", `https://x-access-token@github.com/${slug}.git`, dest], { env, timeoutMs: 600_000 });
    if (!r.ok) throw new Error(`clone of ${slug} failed: ${redactSecrets(r.stderr.trim(), [token])}`);
  } finally {
    try { Deno.removeSync(tmp, { recursive: true }); } catch { /* best effort */ }
  }
}

/** The one final outcome of a run, set after cleanup and the ledger record: the printed JSON, the process exit and the ledger agree. */
type RunFinal = { code?: number; reason?: string | null; stdout?: string; pr?: number | null; published?: boolean };

/** Command: `run <KEY>` */
async function cmdRun(key: string, args: string[]): Promise<number> {
  const fin: RunFinal = {};
  // The Mac's local model lease (PRONTO-3671) is released on every way out of the run, the early `return 3`s included.
  const held: LeaseHolder = { release: null };
  const early = await withLease(held, (h) => runAttempt(key, args, fin, h));
  if (fin.code === undefined) return early;
  if (fin.code === 0 && fin.stdout) console.log(fin.stdout);
  else if (fin.code !== early) console.error(JSON.stringify({ key, exit: fin.code, reason: fin.reason ?? null, pr: fin.pr ?? null, published: fin.published ?? false }));
  // A run that published a PR and still ended non-zero says so on one line `submit` reads (publishedLine): the issue is not put back to Backlog under a PR.
  if (fin.code !== 0 && (fin.pr || fin.published)) console.error(JSON.stringify({ key, pr: fin.pr ?? null, published: fin.published ?? false }));
  return fin.code;
}

async function runAttempt(key: string, args: string[], fin: RunFinal, held: LeaseHolder): Promise<number> {
  const started = new Date().toISOString();
  const inCluster = IN_CLUSTER;
  // In the cluster there is no host ledger and no host repo: the meter keeps the attempts and transcripts (transcripts are staged under the work dir only to be uploaded),
  // and the repo is cloned from GitHub with the scoped token. The Mac-only flags are not read.
  const workDir = inCluster ? (Deno.env.get(CONTROLLER_ENV.workDir) ?? "/work") : "";
  const dbPath = inCluster ? "" : flag(args, "--ledger-db") ?? flag(args, "--db") ?? DEFAULT_DB;
  const projectsDir = inCluster ? join(workDir, "projects") : flag(args, "--projects-dir") ?? flag(args, "--projects") ?? DEFAULT_PROJECTS;
  const repoDir = inCluster ? join(workDir, "repo-src") : flag(args, "--repo") ?? Deno.cwd();
  const repoSlug = flag(args, "--repo-slug");
  if (inCluster && (repoSlug === null || !/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(repoSlug))) {
    console.error("usage: the controller needs --repo-slug <owner/name>");
    return 2;
  }
  const cliCapStr = flag(args, "--cap");
  const cliCap = cliCapStr !== null ? Number(cliCapStr) : null;
  if (cliCapStr !== null && (!Number.isFinite(cliCap) || cliCap! <= 0)) {
    console.error(`invalid --cap value: ${cliCapStr}`);
    return 2;
  }
  // In the cluster the issue's words are files of the issue ConfigMap `submit` made (never arguments); on a Mac they are flags or the board's.
  const issueDir = IN_CLUSTER ? (Deno.env.get(CONTROLLER_ENV.issueDir) ?? "") : "";
  const readIssueFile = (name: string): string | null => {
    try { return Deno.readTextFileSync(join(issueDir, name)); } catch { return null; }
  };
  const cliTitle = IN_CLUSTER ? (issueDir ? readIssueFile(substrateCfg.controllerJob.issueFiles.titleKey) : null) : flag(args, "--title");
  const cliDesc = IN_CLUSTER ? (issueDir ? readIssueFile(substrateCfg.controllerJob.issueFiles.descriptionKey) : null) : flag(args, "--description");
  let model: string;
  try {
    model = resolveImplementModel(flag(args, "--model"));
  } catch (err) {
    console.error((err as Error).message);
    return 2;
  }
  // PRONTO-3671: a model that runs on the Mac's local server is registered at the meter as `upstream: "local"` (so its run never
  // reaches the Claude token), its ActorTemplate carries the model's env, and its `claude` command drops `--max-budget-usd`.
  const localModel = implementLocalOf(model, substrateCfg);
  const dryAdmit = args.includes("--dry-admit");
  if (args.includes("--dry-lock") && !dryAdmit) {
    console.error("--dry-lock needs --dry-admit: alone it would start a real, paid run");
    return 2;
  }
  const fromHead = args.includes("--from-head");
  const requestedTargets = flags(args, "--target");
  const timeoutStr = flag(args, "--timeout-min");
  // Not given: the model's own default (a local model's `implementModel.local.<model>.timeoutMin`), else `runBudget.implementMin`; `runBudgetProblem` reads the same.
  const timeoutMin = timeoutStr !== null ? Number(timeoutStr) : defaultTimeoutMin(model, substrateCfg.controllerJob.runBudget.implementMin, substrateCfg);
  if (!Number.isFinite(timeoutMin) || timeoutMin <= 0) {
    console.error(`invalid --timeout-min value: ${timeoutStr}`);
    return 2;
  }
  if (timeoutMin > substrateCfg.actorDefaults.maxProcessMin) {
    console.error(`--timeout-min ${timeoutMin} may not pass ${substrateCfg.actorDefaults.maxProcessMin} min (actorDefaults.maxProcessMin)`);
    return 2;
  }
  // Its own deadline, starting when Actor 2 is created: a long Claude run must not cut the real gate short.
  // The deadline is at least the sum of the gate steps' timeouts plus 10 min; --verify-timeout-min can only raise it (verifyDeadlineMin).
  const verifyTimeoutStr = flag(args, "--verify-timeout-min");
  const verifyTimeoutFlagMin = verifyTimeoutStr !== null ? Number(verifyTimeoutStr) : 0;
  if (!Number.isFinite(verifyTimeoutFlagMin) || (verifyTimeoutStr !== null && verifyTimeoutFlagMin <= 0)) {
    console.error(`invalid --verify-timeout-min value: ${verifyTimeoutStr}`);
    return 2;
  }
  if (verifyTimeoutFlagMin > substrateCfg.actorDefaults.maxProcessMin) {
    console.error(`--verify-timeout-min ${verifyTimeoutFlagMin} may not pass ${substrateCfg.actorDefaults.maxProcessMin} min (actorDefaults.maxProcessMin)`);
    return 2;
  }
  // A run from the working tree's HEAD has no origin/main base to open a PR against: --from-head never publishes.
  const noPublish = args.includes("--no-publish") || fromHead;
  if (fromHead && !args.includes("--no-publish")) console.error("--from-head implies --no-publish: nothing is pushed and no PR is opened");

  // 1. Admission & host safety
  const profile = substrateCfg.vm.profile;
  // In the cluster the caps are the owner's config as `submit` put it in the factory-caps ConfigMap (mounted), and the transport is known at once.
  const earlyTransport: Transport | null = inCluster ? await resolveKubeTransport(profile) : null;
  let cfg: Awaited<ReturnType<typeof loadUnifiedConfig>>["config"];
  if (inCluster) {
    try {
      cfg = parseCapsConfig(Deno.readTextFileSync(Deno.env.get(CONTROLLER_ENV.capsFile) ?? ""));
    } catch (e) {
      console.error(`admit refused: the caps ConfigMap cannot be read: ${(e as Error).message}`);
      return 3;
    }
  } else {
    const loaded = await loadUnifiedConfig();
    if (!loaded.exists || !loaded.config) {
      console.error(`admit refused: missing ${USER_CONFIG_CUE}`);
      return 3;
    }
    cfg = loaded.config;
  }

  let prior: { kind?: string; pushed_head?: string | null; model?: string | null; exit?: number | null }[];
  let issueSpent = 0;
  let weekSpent = 0;
  if (inCluster) {
    // The meter is the ledger: this issue's earlier attempts come from it. Spend by scope is the meter's to enforce (it admits every call against the attempt, issue and
    // week caps it holds), so the cap given here is the attempt's.
    try {
      prior = await priorAttempts(earlyTransport!, profile, key);
    } catch (e) {
      console.error(`admit refused: the attempt ledger cannot be read: ${(e as Error).message}`);
      return 3;
    }
  } else {
    await importAll(projectsDir, dbPath, null);
    const db = open(dbPath);
    prior = attemptsForKey(db, key);
    const today = dayOf(Date.now())!;
    const weekAgo = dayOf(Date.now() - 6 * 86400_000)!;
    ({ issueSpent, weekSpent } = spendForCaps(db, key, weekAgo, today));
    db.close();
  }
  const limitCheck = checkAttemptLimit(prior, "implement", cfg.job);
  if (!limitCheck.allowed) {
    console.error(`admit refused: ${limitCheck.reason}`);
    console.error(refusalLine("attempt-limit", String(limitCheck.reason)));
    return 3;
  }

  const capDecision = effectiveCap(cfg.caps, issueSpent, weekSpent, cliCap);
  // On a Mac the Mac's free memory, swap and foreign Colima VMs gate a run; in the cluster none of them exists. A release's hold (/tmp/pronto-stacks) is not read in
  // either: slot.ts guards the release lane. The cluster's capacity is asked below.
  let admit: { admitted: boolean; reasons: string[] };
  if (inCluster) {
    admit = checkAdmission({ configExists: true, cap: capDecision.cap, capReason: capDecision.reason }, cfg.admit, { inCluster: true });
  } else {
    const [mem, vms] = await Promise.all([
      readMacMemory(),
      listColimaVms([...Object.keys(cfg.vm), profile]),
    ]);
    admit = checkAdmission({
      configExists: true,
      freeMemFrac: mem.freeMemFrac,
      swapGB: mem.swapGB,
      releaseHeld: false,
      foreignVms: vms.foreignRunning,
      cap: capDecision.cap,
      capReason: capDecision.reason,
      admit: cfg.admit,
    }, cfg.admit);
  }
  if (!admit.admitted) {
    console.error(`admit refused: ${admit.reasons.join("; ")}`);
    if (!capDecision.allowed && capDecision.limiting === "issue cap") console.error(refusalLine("issue-cap", admit.reasons.join("; ")));
    return 3;
  }

  if (inCluster) {
    try {
      await cloneScopedRepo(repoSlug!, repoDir);
    } catch (e) {
      console.error(`admit refused: ${(e as Error).message}`);
      return 3;
    }
  }

  const repoKind = await detectRepoKind(repoDir);
  let wf: ReturnType<typeof buildProntoWorkflowCommands>;
  try {
    // Actor 2's verbs for a pronto target come from the trusted base commit (the ref the base bundle is cut from), never Actor 1's tree.
    let targetConfig: { admittedTargets?: { path: string; admitted?: boolean; fromRoot?: boolean; verbs?: string[]; verifyVerbs?: string[]; timeoutSec?: number; env?: Record<string, string> }[] } | undefined;
    if (repoKind === "pronto") {
      const baseRef = fromHead ? "HEAD" : "refs/remotes/origin/main";
      const cfgRes = await runCmd("git", ["-C", repoDir, "show", `${baseRef}:tools/factory/config.json`]);
      if (!cfgRes.ok) throw new Error(`could not read tools/factory/config.json at trusted ${baseRef}: ${cfgRes.stderr.trim()}`);
      try { targetConfig = JSON.parse(cfgRes.stdout); } catch { throw new Error(`tools/factory/config.json at ${baseRef} is not valid JSON`); }
    }
    // Validated at admission so an unsupported or excluded --target never starts a paid run.
    wf = buildProntoWorkflowCommands(repoKind, {
      includeBrawlChess: !args.includes("--no-brawl-chess"),
      targets: requestedTargets,
      targetConfig,
    });
  } catch (err) {
    console.error(`admit refused: ${(err as Error).message}`);
    return 3;
  }
  const transport = earlyTransport ?? await resolveKubeTransport(profile);
  if (!dryAdmit && !inCluster) {
    const refused = await admitDisk(profile);
    if (refused !== null) return refused;
  }
  // The node check (two Ready workers, the roles on different nodes) needs nodes read cluster-wide, which the controller's Roles do not hold: in the cluster the
  // pools' readiness is checked below and each actor's placement after it resumes (`actorPlacementProblem`: the roles never share a node).
  let nodesStatus: ReturnType<typeof parseNodeStatuses> | null = null;
  let placement: ReturnType<typeof planMultiNodeActors> | null = null;
  if (!inCluster) {
    const nodesRes = await runKubectl(transport, profile, ["get", "nodes", "-o", "json"]);
    if (!nodesRes.ok) {
      console.error(`admit refused: could not inspect nodes: ${nodesRes.stderr.trim()}`);
      return 3;
    }
    nodesStatus = parseNodeStatuses(nodesRes.stdout);
    placement = planMultiNodeActors(nodesStatus, substrateCfg.workerPools);
    if (!placement.valid || !placement.implement || !placement.verify) {
      console.error(`admit refused: ${placement.reason ?? "invalid multi-node placement"}`);
      return 3;
    }
  }
  const drifted = await checkClusterConfig(transport, profile);
  if (drifted !== null) {
    console.error(`admit refused: ${drifted}`);
    return 3;
  }
  const poolReady = await checkWorkerPoolsReady(transport, profile);
  if (!poolReady.ready) {
    console.error(`admit refused: WorkerPools not Ready: ${JSON.stringify(poolReady.byName)}`);
    return 3;
  }

  // The meter holds the Claude token and meters every call: with no meter, no Claude Secret or no controller token, nothing is started.
  const notReady = await meterReady(transport, profile);
  if (notReady !== null) {
    console.error(`admit refused: ${notReady}`);
    return 3;
  }

  // Admission by the cluster's capacity: a free worker in each role's pool, counted from the live actors. With none free the run waits (the slot-wait
  // budget, --max-wait-min) and then is refused; --dry-admit looks once and says what it found.
  const maxWaitStr = flag(args, "--max-wait-min");
  const maxWaitMin = maxWaitStr !== null ? Number(maxWaitStr) : substrateCfg.admission.maxWaitMin;
  if (!Number.isFinite(maxWaitMin) || maxWaitMin < 0) {
    console.error(`invalid --max-wait-min value: ${maxWaitStr}`);
    return 2;
  }
  let capacity;
  try {
    capacity = await waitForCapacity(transport, profile, ["implement", "verify"], dryAdmit ? 0 : maxWaitMin, (l) => console.error(`[run ${key}] ${l}`));
  } catch (err) {
    console.error(`admit refused: ${(err as Error).message}`);
    return 3;
  }
  if (!capacity.admitted) {
    console.error(`admit refused: ${capacity.reasons.join("; ")}`);
    return 3;
  }

  if (dryAdmit) {
    // `--dry-lock`: also opens and closes an attempt at the meter (kind `review`: it is not an implement attempt, so the issue's attempt limit does not count it),
    // which shows the controller reaches the state API and holds the run lock; nothing is started or spent.
    let lock: { n: number; state: string | null } | null = null;
    if (args.includes("--dry-lock")) {
      try {
        lock = await dryLock(transport, profile, key, capDecision.cap);
      } catch (e) {
        console.error(`admit refused: ${(e as Error).message}`);
        return 3;
      }
    }
    console.log(JSON.stringify({
      key,
      repoKind,
      attempt: limitCheck.nextN,
      capUsd: capDecision.cap,
      nodes: nodesStatus,
      placement,
      capacity: capacity.roles,
      workerPools: poolReady,
      workflowCommands: wf.commands.length,
      meter: { ready: true, caps: meterCaps(capDecision.cap, cfg.caps) },
      ...(lock ? { lock } : {}),
      admitted: true,
    }, null, 2));
    return 0;
  }

  // In the cluster the board is not reachable: `submit` read the issue on the Mac and passed its title and description.
  if (inCluster && !cliTitle) {
    console.error("admit refused: the controller has no issue title (submit passes it as the issue ConfigMap's files)");
    return 3;
  }
  const issueInfo = await loadIssueDetails(key, repoDir, cliTitle, cliDesc);
  // The controller never reads the Claude token: the meter holds it. This run has its own key (the Secret atenet-egress reads it from) and its
  // registration at the meter.
  // The meter's own Claude token cannot be read from here (it holds it; the state API does not report it), so the early refusal stays on what
  // `provision-secret` copies into the cluster: the Keychain credential must not expire within the run. (The value is not kept.)
  // (In the cluster there is no Keychain: the meter, which holds the token, is the one that refuses a call it cannot make.)
  if (!inCluster) {
    try {
      await readClaudeToken(tokenMarginMs(timeoutMin));
    } catch (err) {
      console.error(`admit refused: ${(err as Error).message}`);
      return 3;
    }
  }
  // The Mac's local model lease (PRONTO-3671), taken after admission and capacity (a lease must not be held while a cluster worker
  // is waited for) and before the attempt is opened: a refusal moves no board, opens no attempt and spends nothing. `--dry-admit`
  // takes none: it creates neither the attempt nor the actors, and its own narrow permissions cannot run the helpers.
  if (localModel !== null && !inCluster && !dryAdmit) {
    console.error(`[run ${key}] taking the local model lease (--model ${model})`);
    const lease = await takeLocalLease(Deno.pid, localFailuresBefore(prior, substrateCfg));
    if (!lease.ok) {
      console.error(`admit refused: ${lease.reason}`);
      return 3;
    }
    held.release = lease.release;
    console.error(`[run ${key}] local model lease taken: the run writes its code on the Mac`);
  }
  // In the cluster the Job's own run id (`submit` made it) is the run's: the meter, the actor templates and the Job's annotation then name the same run.
  const mr = newMeterRun(inCluster ? Deno.env.get(CONTROLLER_ENV.runId) || undefined : undefined);
  const meterTunnels = new Set<ProxyHandle>();
  mr.tunnels = meterTunnels;

  // The run lock (PRONTO-3374): an attempt opened at the meter, whose ledger is the single authority. One active attempt per issue: a second run of the
  // same issue is refused here, before anything is started or spent, and so is a run that cannot reach the meter (fail closed). Every exit past this point
  // ends the attempt in the terminal state its exit code means (`closeAttempt`).
  // Set once the live phase can be aborted: a heartbeat that learns the lock is gone (the meter ended this attempt for silence and let another run in) stops the run.
  let lockLost: ((why: string) => void) | null = null;
  const state = new StateClient((method, path, body) => meterCall(transport, profile, mr, method, path, body), {
    log: (l) => console.error(redactSecrets(l, [mr.runKey])),
    onLost: (why) => lockLost?.(why),
  });
  let attemptEnded = false;
  // Set right before Claude is started: a run that ends earlier (the board gate, a stale image, a setup error, an early signal) spent nothing, and the ledger says so:
  // every close carries it unless the caller passes its own.
  let claudeStarted = false;
  const closeAttempt = async (exit: number, why: string | null, fields: MoveFields = {}) => {
    if (attemptEnded) return;
    attemptEnded = true;
    const withStarted: MoveFields = fields.claudeStarted === undefined ? { ...fields, claudeStarted: claudeStarted ? 1 : 0 } : fields;
    await state.close(exit, why === null ? null : capReason(redactSecrets(why, [mr.runKey]), meterRules.attempts.fields.reason), withStarted).catch((e) => console.error(`attempt not closed: ${(e as Error).message}`));
  };
  const closeStateTunnels = async () => {
    if (mr.tunnel) await mr.tunnel.close().catch(() => {});
    mr.tunnel = null;
    for (const t of [...meterTunnels]) await t.close().catch(() => {});
  };
  // From the lock until the run's own signal handler is in place, a signal ends the attempt (interrupted, exit 7) and the process: nothing is left holding the issue.
  const earlySig = () => {
    closeAttempt(7, "interrupted").finally(() => closeStateTunnels()).finally(() => Deno.exit(130));
  };
  {
    let opened;
    try {
      mr.tunnel = await startMeterTunnel(transport, profile, meterTunnels);
      opened = await state.open({ issue: key, kind: "implement", runId: mr.runId, capUsd: capDecision.cap });
    } catch (e) {
      opened = { ok: false as const, why: "error" as const, status: null, message: `the attempt ledger cannot be reached: ${(e as Error).message}` };
    }
    if (!opened.ok) {
      await closeStateTunnels();
      console.error(`admit refused: ${opened.why === "held" ? `the run lock is held: ${opened.message}` : opened.message}`);
      return 3;
    }
    if (opened.takenOver !== null) console.error(`meter: attempt ${opened.takenOver} of ${key} had no sign of life and was ended; this run took its lock`);
    state.startHeartbeat(substrateCfg.controller.heartbeatMs);
    // `submit` moves the board when it reads this line: the lock is held, so the run is admitted.
    if (inCluster) console.error(`${ADMITTED_MARKER} ${key} attempt ${opened.n}`);
    Deno.addSignalListener("SIGINT", earlySig);
    Deno.addSignalListener("SIGTERM", earlySig);
  }


  // The board gate (PRONTO-3642): in the cluster the board move is `submit`'s, so no actor starts before `submit` says (`data.board` of the issue ConfigMap) that the issue is
  // Implementing under this run's claim. Another session's pull that took it, a move that failed, or a `submit` that never answers ends the attempt with nothing spent.
  if (inCluster) {
    const limitS = substrateCfg.controllerJob.boardWaitS;
    const began = Date.now();
    for (;;) {
      const got = await runKubectl(transport, profile, ["get", "configmap", issueConfigMapName(key), "-n", substrateCfg.namespace, "-o", "jsonpath={.data.board}"], { timeoutMs: substrateCfg.controllerJob.patchTimeoutS * 1000 }).catch(() => null);
      const gate = boardGate(got?.ok ? got.stdout : null, Math.round((Date.now() - began) / 1000), limitS);
      if (gate.action === "go") break;
      if (gate.action === "end") {
        console.error(`[run ${key}] ${gate.reason}; ending the run before any actor starts`);
        Deno.removeSignalListener("SIGINT", earlySig);
        Deno.removeSignalListener("SIGTERM", earlySig);
        await closeAttempt(3, `board gate: ${gate.reason}`, { claudeStarted: 0 });
        await closeStateTunnels();
        return 3;
      }
      await new Promise((r) => setTimeout(r, 5000));
    }
  }

  if (!args.includes("--skip-devflow") && !inCluster) {
    const devflow = join(REPO_ROOT, "bin", "pronto-devflow");
    // Only the board's own variables beside the allow-listed PATH/HOME: no OAuth token reaches the devflow process.
    const planeEnv: Record<string, string> = {};
    for (const n of ["PLANE_API_KEY", "PLANE_TOKEN", "PLANE_BASE_URL", "PLANE_WORKSPACE_SLUG"]) {
      const v = Deno.env.get(n);
      if (v !== undefined) planeEnv[n] = v;
    }
    const st = await runCmd(devflow, ["start", repoDir, key], { env: planeEnv }).catch(async (e) => {
      Deno.removeSignalListener("SIGINT", earlySig);
      Deno.removeSignalListener("SIGTERM", earlySig);
      await closeAttempt(6, `devflow start threw: ${(e as Error).message}`.slice(0, 500), { claudeStarted: 0 });
      await closeStateTunnels();
      throw e;
    });
    if (!st.ok) {
      console.error(`devflow start ${key} failed: ${st.stderr.trim()}`);
      Deno.removeSignalListener("SIGINT", earlySig);
      Deno.removeSignalListener("SIGTERM", earlySig);
      await closeAttempt(3, `devflow start failed: ${st.stderr.trim()}`.slice(0, 500), { claudeStarted: 0 });
      await closeStateTunnels();
      return 3;
    }
  }

  // The meter numbers attempts (one past the issue's highest); a host ledger's count is the same number on a Mac that keeps one.
  const attemptN = inCluster ? (state.n ?? limitCheck.nextN) : limitCheck.nextN;
  const slugBranch = branchName(key, issueInfo.title);
  const shortId = runShortId(mr.runId);
  const actorA = `fa-${key.toLowerCase()}-${shortId}`;
  const actorB = `fb-${key.toLowerCase()}-${shortId}`;
  const createdActors = new Set<string>();
  const createdTemplates = new Set<string>();
  const activeProxies = new Set<ProxyHandle>();
  // Bundles and clones are big: in the cluster they go to the work volume, not the small /tmp.
  const tmpDir = Deno.makeTempDirSync({ prefix: "factory-sub-", ...(inCluster ? { dir: workDir } : {}) });

  let exitCode = 6;
  let reason: string | null = null;
  let costUsd: number | null = null;
  // The exit `actorGoneVerdict` (PRONTO-3764) read off the actor's own state when a poll of its command failed past its retries; null while the
  // run's own verdict stands.
  let actorGoneExit: number | null = null;
  // The last good figure the meter watcher read: a run that dies before its own read falls back to it, and to the meter's settled spend.
  let lastMeterSettled: number | null = null;
  let ledgerCostUsd: number | null = null;
  let session: string | null = null;
  let headSha: string | null = null;
  let prNumber: number | null = null;
  let pushedHead: string | null = null;
  let verifyClone: string | null = null;
  let published = false;
  let meterWatch: ReturnType<typeof setInterval> | null = null;
  // Why the meter stopped this run (a cap), once it did; the watcher aborts the live phase and the run ends with exit 5.
  let meterStop: string | null = null;
  let meterSummary: ReturnType<typeof meterFigures> | null = null;
  let proxyA: ProxyHandle | null = null;
  let proxyB: ProxyHandle | null = null;

  // One AbortController per phase (implement, post-processing, verify): a deadline that fires in one never dooms the next.
  // Eviction and signals are sticky: they abort the live phase and every later one.
  let phase = new AbortController();
  let stickyAbort: string | null = null;
  const abortLive = (why: string, sticky: boolean) => {
    if (sticky) stickyAbort ??= why;
    phase.abort(new PhaseAbort(why));
  };
  const newPhase = (): void => {
    phase = new AbortController();
    if (stickyAbort !== null) phase.abort(new PhaseAbort(stickyAbort));
  };
  const PUBLISH_BUDGET_MIN = substrateCfg.controllerJob.runBudget.publishMin;
  const samples: { atMs: number; freeMemFrac: number; swapGB: number }[] = [];
  // Until Claude starts, the setup (actor create, repo copy, the image check) has its own budget: --timeout-min is Claude's alone
  // (attempt 5 of PRONTO-946 lost ~5 of its 25 minutes to the setup before Claude ran, and the watcher's abort pre-empted the transcript).
  let deadlineMs = Date.now() + SETUP_BUDGET_MIN * 60_000;
  let deadlineMin = SETUP_BUDGET_MIN;
  // One line per phase on stderr (elapsed seconds, no secrets), so a quiet run says where it is.
  const runStarted = Date.now();
  const progress = (msg: string): void => console.error(`[run ${key}] +${Math.round((Date.now() - runStarted) / 1000)}s ${msg}`);
  const watcher = setInterval(async () => {
    // Memory is sampled before the deadline is looked at: a run already past its deadline can still be evicted (sticky), never missed. (Only on a Mac: a pod has
    // its own memory limit, which the cluster enforces.)
    try {
      const m = inCluster ? { freeMemFrac: null, swapGB: null } : await readMacMemory();
      if (m.freeMemFrac !== null && m.swapGB !== null) {
        samples.push({ atMs: Date.now(), freeMemFrac: m.freeMemFrac, swapGB: m.swapGB });
        const ev = shouldEvict(samples, cfg.evict);
        if (ev.evict) abortLive(`evicted: ${ev.reason}`, true);
      }
    } catch (e) {
      console.error(`memory sample failed: ${e instanceof Error ? e.message : String(e)}`);
    } finally {
      if (Date.now() > deadlineMs) abortLive(`timeout after ${deadlineMin} min`, false);
    }
  }, 5000);

  // The create in flight (the token Secret or an actor): a teardown waits for it to land or fail, so what it made is deleted too.
  let pending: Promise<unknown> | null = null;
  // A thunk, so a create is never started once teardown has begun (it would land after the teardown walked its sets).
  const track = <T>(start: () => Promise<T>): Promise<T> => {
    if (cleanupRun) throw new Error("teardown started; refusing a new create");
    const op = start();
    pending = op;
    return op;
  };
  // One teardown whichever path (the run's own finally or a signal) asks first.
  let cleanupRun: Promise<string[]> | null = null;
  const cleanup = (): Promise<string[]> => cleanupRun ??= cleanupOnce();
  const cleanupOnce = async (): Promise<string[]> => {
    const remaining: string[] = [];
    clearInterval(watcher);
    // Actors first: a live actor is what spends, so a signal stops it before anything is waited on. An actor whose create lands during the wait below is deleted by the second pass.
    for (const p of [...activeProxies]) await p.close().catch(() => {});
    const deleteActors = async (final: boolean) => {
      for (const a of [...createdActors]) {
        const leaks = await teardownActor(transport, profile, a);
        if (leaks.length === 0) createdActors.delete(a);
        else if (final) for (const l of leaks) { console.error(`LEAK: ${l}`); remaining.push(l); }
      }
    };
    await deleteActors(false);
    if (!await settlePending(pending)) {
      const msg = "create still in flight at teardown";
      console.error(`LEAK: ${msg}`);
      remaining.push(msg);
    }
    await deleteActors(true);
    // After the actors: a template with a live actor cannot be deleted. Every exit path (finally or signal) comes through here.
    for (const l of await deleteRunTemplates(transport, profile, createdTemplates)) { console.error(`LEAK: ${l}`); remaining.push(l); }
    if (meterWatch !== null) clearInterval(meterWatch);
    meterWatch = null;
    await endMeterRun(transport, profile, mr);
    for (const t of [...meterTunnels]) await t.close().catch(() => {});
    if (mr.secretCreated) {
      try {
        await deleteRunKeySecret(transport, profile, mr);
      } catch (e) {
        console.error(`LEAK: ${(e as Error).message}`);
        remaining.push((e as Error).message);
      }
    }
    leakedCount += remaining.length;
    return remaining;
  };

  /** What the attempt's last move carries: the run's own figures at the moment it ends. */
  const attemptFields = (): MoveFields => ({
    session, pr: prNumber, head: headSha, pushedHead, claudeCostUsd: costUsd, claudeStarted: claudeStarted ? 1 : 0,
  });
  // Only one path (a signal or the run's own finally) records the attempt; the signal path then exits.
  let attemptRecorded = false;
  // Set first thing in the finally: from then on a signal is absorbed (never the default action) while the main path tears down and records.
  let finalizing = false;
  const sigHandler = () => {
    if (finalizing || attemptRecorded) return;
    attemptRecorded = true;
    abortLive("interrupted", true);
    // Its own outcome: the main path may set exitCode (even 0) while the teardown waits, and must not change what the signal records.
    let sigExit = 7;
    let sigReason = "interrupted";
    cleanup().then((leaked) => {
      if (leaked.length > 0) {
        sigExit = LEAK_EXIT;
        sigReason = `interrupted; cleanup leaked ${leaked.length} resource(s): ${leaked.join("; ")}`;
      }
    }).finally(async () => {
      await closeAttempt(sigExit, sigReason, attemptFields());
      await closeStateTunnels();
      if (!inCluster) {
        try {
          const rdb = open(dbPath);
          recordAttempt(rdb, {
            key, n: attemptN, kind: "implement", started, ended: new Date().toISOString(),
            cap_usd: capDecision.cap, claude_cost_usd: costUsd, session, exit: sigExit,
            reason: redactSecrets(sigReason, [mr.runKey]), pr: prNumber, head: headSha, pushed_head: pushedHead,
            claude_started: claudeStarted ? 1 : 0, model,
          });
          rdb.close();
        } catch { /* best effort */ }
      }
      try { Deno.removeSync(tmpDir, { recursive: true }); } catch { /* best effort */ }
      // This path ends the process, so the run's own finally never runs: the Mac's local model lease is freed here too (PRONTO-3671).
      held.release?.();
      Deno.exit(sigExit === LEAK_EXIT ? LEAK_EXIT : 130);
    });
  };
  Deno.removeSignalListener("SIGINT", earlySig);
  Deno.removeSignalListener("SIGTERM", earlySig);
  Deno.addSignalListener("SIGINT", sigHandler);
  Deno.addSignalListener("SIGTERM", sigHandler);
  lockLost = (why) => {
    // Exit 5 (a stop by the meter, like a cap): the meter ended this attempt, so it is not this run's to finish.
    meterStop ??= `stopped by the meter: ${why}`;
    abortLive(meterStop, false);
  };

  try {
    progress("admitted; preparing the namespace and atespace");
    await ensureNamespaceAndAtespace(transport, profile);
    await sweepLeftovers(transport, profile, progress);
    // This run's own ActorTemplates, named by its run id: created here, deleted in the teardown, never recreated or shared. A local
    // implement run's template carries the model's env (PRONTO-3671), so nothing Claude Code starts on its own reaches Anthropic.
    await track(() => createRunTemplates(transport, profile, mr.runId, createdTemplates, localModel?.env ?? []));
    progress("actor templates ready; creating Actor 1");
    // The run key's Secret and the registration come first: the actor's route reads the key from the Secret. (Marked before the create
    // inside, so a half-applied create is still deleted at teardown.) A local run is registered for the meter's local upstream, so its
    // calls go to the Mac's model server and the meter never reads its Claude credential for them.
    await track(() => startMeterRun(transport, profile, mr, { issue: key, ...(localModel ? { upstream: localModel.upstream } : {}), caps: meterCaps(capDecision.cap, cfg.caps) }, meterTunnels));
    // The meter's word is the run's stop: when a cap is crossed the run's state turns `stopped` and the live phase is aborted from here, outside the sandbox.
    let pollFailures = 0;
    let polling = false;
    meterWatch = setInterval(async () => {
      if (meterStop !== null || polling) return;
      polling = true;
      try {
        // No answer is not "all well": too many in a row stop the run (a run the controller cannot see is one it cannot cap).
        const watched = await meterStatus(transport, profile, mr);
        const poll = meterPoll(pollFailures, watched);
        pollFailures = poll.failures;
        // The last good figure (PRONTO-3764): a run that dies before its own read still reports what the meter had settled.
        const watchedSettled = meterFigures(watched).settled?.attempt;
        if (typeof watchedSettled === "number") lastMeterSettled = watchedSettled;
        if (poll.stop !== null) {
          meterStop = poll.stop;
          abortLive(poll.stop, false);
        }
      } finally {
        polling = false;
      }
    }, substrateCfg.controller.pollMs);

    // Actor 1: implement, on the implement pool; its one route is the meter's, with this run's key injected
    await track(() => createAndResumeActor({
      transport,
      profile,
      actorName: actorA,
      templateName: actorTemplateName(mr.runId, "implement"),
      injectCredential: true,
      runId: mr.runId,
      role: "implement",
      signal: phase.signal,
      createdActors,
    }));
    progress(`Actor 1 ${actorA} resumed; starting its proxy`);
    proxyA = await track(() => startActorProxy(transport, profile, substrateCfg.atespace, actorA, activeProxies));
    progress("Actor 1 proxy ready; copying the repo");

    const mainBundle = join(tmpDir, "main.bundle");
    const base = await prepareRepoBundle(repoDir, mainBundle, tmpDir, fromHead, !inCluster);
    const remoteBasePath = base.isShallowTar ? "/work/main.tar" : "/work/main.bundle";
    const baseCloneStep = base.isShallowTar
      ? "rm -rf /work/base.git /work/repo && mkdir -p /work/base.git && tar -xf /work/main.tar -C /work/base.git && rm -f /work/main.tar && git -c core.hooksPath=/dev/null clone -b main file:///work/base.git /work/repo && rm -rf /work/base.git"
      : "rm -rf /work/repo && git -c core.hooksPath=/dev/null clone -b main /work/main.bundle /work/repo && rm -f /work/main.bundle";

    await actorUploadFile(proxyA.url, base.baseArchivePath, remoteBasePath, phase.signal);

    const initGit = await actorRunProcess(proxyA.url, {
      command: [
        "set -eu",
        baseCloneStep,
        `cd /work/repo`,
        `git -c core.hooksPath=/dev/null checkout -B ${shellQuote(slugBranch)} main`,
        "mkdir -p /work/claude",
      ].join(" && "),
      cwd: "/work",
      timeoutMs: 120_000,
    }, { abortSignal: phase.signal });
    if (initGit.code !== 0) {
      throw new Error(`Actor 1 git setup failed: ${initGit.stderr}`);
    }

    progress("Actor 1 repo ready; checking the image's init, sayt version, cue-budget wrapper and toolchain pins");
    // Before any spend, the actor's PID 1 must be tini (PRONTO-3627): a Deno PID 1 never reaps, so the target's slot suite would fail on zombies; it is the image's own property, so it runs first of all.
    // Then the sayt the image carries must be the one the checkout's saytw pins, or Actor 2's offline `./saytw generate` would try to download it (PRONTO-3562).
    // Then the cue-budget wrapper must engage there (PRONTO-3764): no container marker (machine/cue's passthrough would run cue raw) and the wrapper present.
    // The sayt check runs before the pins check: saytw is also a hashed pin file, so a stale image after a sayt bump would otherwise fail below with the generic message instead of naming both versions.
    const initA = await initFailure(proxyA.url, phase.signal);
    if (initA !== null) {
      exitCode = 3;
      throw new Error(initA);
    }
    const cueA = await cueBudgetFailure(proxyA.url, phase.signal);
    if (cueA !== null) {
      exitCode = 3;
      throw new Error(cueA);
    }
    const saytA = await saytVersionFailure(proxyA.url, phase.signal);
    if (saytA !== null) {
      exitCode = 3;
      throw new Error(saytA);
    }
    // Also before any spend: main's hatch-src lockfile and the app's mise.lock, cue module and saytw must be what the image was built with (sandbox/actor/hatch-deps.sh). A refusal, not a failed run: exit 3.
    const depsA = await hatchDepsFailure(proxyA.url, phase.signal);
    if (depsA !== null) {
      exitCode = 3;
      throw new Error(depsA);
    }
    // The target app is brawl-chess (the checks above name apps/brawl-chess too). Actor 1 only; Actor 2 and the PR gate keep UNIT_ALL=1.
    progress(`Actor 1 unit-suite records: ${await seedUnitRecords(proxyA.url, "brawl-chess", phase.signal)}`);

    const brief = buildBrief({ key, title: issueInfo.title, description: issueInfo.description }, "", wf.steps);
    // PRONTO-3671: `implementClaudeCommand` (substrate.js) is the whole line: `--max-budget-usd` for a model that runs on Anthropic,
    // `--tools` and `--append-system-prompt` for one that runs on the Mac and costs no dollars.
    const claudeCmd = implementClaudeCommand(model, capDecision.cap, substrateCfg);
    // --timeout-min starts here. The watcher's deadline is a minute later, so the process's own timeout fires first and the run still
    // reads the transcript (a watcher abort skips it).
    deadlineMs = Date.now() + (timeoutMin + 1) * 60_000;
    deadlineMin = timeoutMin;
    progress(`claude starting (model ${model}, timeout ${timeoutMin} min)`);
    // The attempt must be `running` at the meter before Claude spends anything: a move that does not land stops the run here.
    const toRunning = await state.move("running", { claudeStarted: 1 });
    if (!toRunning.ok) throw new Error(`the attempt ledger did not take running: ${toRunning.message ?? toRunning.state}`);
    claudeStarted = true;
    // Progress that survives a kill (PRONTO-3764): while Claude works, the transcripts that grew go to the meter and one line says what the
    // actor is doing and holding. A pass that cannot be read is logged and never fails the run.
    const snapshots = startActorSnapshots({
      proxyUrl: proxyA.url,
      state,
      dir: join(tmpDir, "snapshots"),
      mr,
      transport,
      profile,
      say: progress,
      signal: phase.signal,
    });
    let claudeProc: ActorProcessResult;
    try {
      claudeProc = await actorRunProcess(proxyA.url, {
        command: claudeCmd,
        cwd: "/work/repo",
        stdin: brief,
        timeoutMs: timeoutMin * 60_000,
      }, { abortSignal: phase.signal });
    } catch (err) {
      // A poll that failed past its retries: the actor's own state says how it ended — an out-of-memory kill above all — before the run does.
      // A run the phase aborted (an eviction, a deadline, a signal) keeps its own reason; nothing is read there.
      const gone = phase.signal.aborted ? null : await actorEndVerdict(transport, profile, actorA, snapshots.lastMemory());
      if (gone !== null) {
        actorGoneExit = gone.exit;
        throw new Error(`${(err as Error).message}; ${gone.reason}`);
      }
      throw err;
    } finally {
      await snapshots.stop();
    }
    progress(`claude finished (code ${claudeProc.code}${claudeProc.timedOut ? ", timed out" : ""})`);
    // The meter's own figures for the run (every call through it, whoever made it), read before the key is revoked.
    const finalStatus = await meterStatus(transport, profile, mr);
    if (finalStatus) {
      meterSummary = meterFigures(finalStatus);
      progress(`meter: ${meterSummary.calls ?? "?"} calls, settled attempt $${(meterSummary.settled as { attempt?: number } | null)?.attempt ?? "?"}${meterSummary.stopped ? `, stopped (${meterSummary.stopReason})` : ""}`);
      meterStop ??= meterStopReason(finalStatus);
    }

    // The implement deadline stops counting here: transcript extraction, import, bundle export, gitleaks and teardown get their own budget.
    newPhase();
    phase.signal.throwIfAborted();
    deadlineMs = Date.now() + POST_BUDGET_MIN * 60_000;
    deadlineMin = POST_BUDGET_MIN;
    const parsed = parseClaudeResult(claudeProc.stdout, claudeProc.code ?? 1);
    exitCode = parsed.exit;
    reason = parsed.reason;
    // A local run's calls cost nothing (prices.json's zero rates), so its figure is 0 whatever the transcript's own report says:
    // the attempt's spend is the meter's call and output-token caps, and the ledger's list price of a free model is 0 too.
    costUsd = localModel !== null ? 0 : parsed.costUsd;
    session = parsed.session;
    if (claudeProc.timedOut) {
      exitCode = 7;
      reason = `claude ran out of its --timeout-min (${timeoutMin} min)`;
    }
    // A run the meter cut (a cap) is a budget stop, whatever Claude made of its cut stream; one that finished clean stays finished.
    ({ exit: exitCode, reason } = exitWithMeter({ exit: exitCode, reason, meterStop }));

    await extractTranscriptsFromActor(proxyA.url, `factory-${key}-${attemptN}`, projectsDir, phase.signal).catch((e) => progress(`transcript extraction failed: ${redactSecrets((e as Error).message, [mr.runKey])}`));
    // The transcripts go to the meter's ledger volume too (a failure is logged, never the run's): the meter holds them beside the attempt.
    await uploadTranscripts(state, join(projectsDir, `factory-${key}-${attemptN}`)).catch((e) => progress(`transcript upload failed: ${redactSecrets((e as Error).message, [mr.runKey])}`));
    // A timed-out Claude prints no result, so its session is the newest transcript the host copied for this attempt.
    if (session === null) session = newestTranscriptSession(join(projectsDir, `factory-${key}-${attemptN}`));
    // The admission import ran before this run's transcript existed: import again so the ledger holds this attempt's requests now,
    // and the run reports the ledger's list price beside Claude's own figure (they differ only if one of them is wrong).
    if (!inCluster) try {
      await importAll(projectsDir, dbPath, null);
      if (session) {
        const ldb = open(dbPath);
        try { ledgerCostUsd = sessionListUsd(ldb, session); } finally { ldb.close(); }
        // No figure from Claude (it timed out): the row carries the ledger's list price rather than nothing.
        if (localModel === null && costUsd === null) costUsd = ledgerCostUsd;
      }
    } catch (e) {
      console.error(`ledger import after the run failed: ${(e as Error).message}`);
    }

    if (exitCode !== 0) {
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason: reason ?? "claude failed" }), [mr.runKey]));
      return exitCode;
    }

    progress("transcript read; checking what Claude left");
    // The same check on what Claude left: a change to hatch-src's dependencies fails here, before Actor 2 is created.
    // Claude may have moved saytw: name the sayt mismatch, not a download failure later (PRONTO-3562).
    const saytA2 = await saytVersionFailure(proxyA.url, phase.signal);
    if (saytA2 !== null) {
      exitCode = 6;
      reason = `${saytA2} (the branch is not published)`;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
      return exitCode;
    }
    const depsA2 = await hatchDepsFailure(proxyA.url, phase.signal);
    if (depsA2 !== null) {
      exitCode = 6;
      reason = `${depsA2} (the branch is not published)`;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
      return exitCode;
    }

    progress("exporting Actor 1's commits");
    // Export Actor 1 delta bundle (`main..slugBranch`) and sanitize on controller before forwarding to Actor 2
    const countProc = await actorRunProcess(proxyA.url, {
      command: `git -c safe.directory=/work/repo -C /work/repo rev-list --count main..${shellQuote(slugBranch)}`,
      cwd: "/work",
      timeoutMs: 60_000,
    }, { abortSignal: phase.signal });
    if (countProc.code !== 0) {
      exitCode = 8;
      reason = `Actor 1 commit count failed: ${countProc.stderr}`;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
      return exitCode;
    }
    const commitCount = Number(countProc.stdout.trim());
    let changedFiles: string[] = [];
    let verifiedBundle: string | null = null;

    if (commitCount === 0) {
      if (!args.includes("--allow-empty-diff")) {
        exitCode = 8;
        reason = "no changed files to publish";
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }
      headSha = base.baseSha;
    } else {
      const packProc = await actorRunProcess(proxyA.url, {
        command: `git -c safe.directory=/work/repo -C /work/repo bundle create /work/out.bundle main..${shellQuote(slugBranch)}`,
        cwd: "/work",
        timeoutMs: 120_000,
      }, { abortSignal: phase.signal });
      if (packProc.code !== 0) {
        exitCode = 8;
        reason = `Actor 1 delta bundle export failed: ${packProc.stderr}`;
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }

      const outBundle = join(tmpDir, "out.bundle");
      await actorDownloadFile(proxyA.url, "/work/out.bundle", outBundle, phase.signal);
      const outStat = Deno.lstatSync(outBundle);
      if (!outStat.isFile || outStat.isSymlink || outStat.size > MAX_TRANSFER_BYTES) {
        exitCode = 8;
        reason = "refused non-regular or oversized bundle from Actor 1";
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }

      verifyClone = join(tmpDir, "verify-clone");
      const cl = await runCmd("git", ["clone", "--no-checkout", "--no-local", "-c", "core.hooksPath=/dev/null", base.seedDir, verifyClone], { timeoutMs: GIT_TIMEOUT_MS });
      if (!cl.ok) {
        exitCode = 8;
        reason = `controller clone failed: ${cl.stderr.trim()}`;
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }
      const fe = await runCmd("git", ["-C", verifyClone, "-c", "core.hooksPath=/dev/null", "fetch", outBundle, `${slugBranch}:refs/heads/${slugBranch}`], { timeoutMs: GIT_TIMEOUT_MS });
      if (!fe.ok) {
        exitCode = 8;
        reason = `bundle fetch failed: ${fe.stderr.trim()}`;
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }
      const headRes = await runCmd("git", ["-C", verifyClone, "rev-parse", `refs/heads/${slugBranch}`], { timeoutMs: GIT_TIMEOUT_MS });
      headSha = headRes.stdout.trim();
      const ancRes = await runCmd("git", ["-C", verifyClone, "merge-base", "--is-ancestor", base.baseSha, `refs/heads/${slugBranch}`], { timeoutMs: GIT_TIMEOUT_MS });
      const diffRes = await runCmd("git", ["-C", verifyClone, "diff", "--no-renames", "-z", "--name-only", `${base.baseSha}...refs/heads/${slugBranch}`], { timeoutMs: GIT_TIMEOUT_MS });
      const changed = evaluateChangedFiles({
        commitCount,
        diffOk: diffRes.ok,
        diffStdout: diffRes.stdout,
        headOk: headRes.ok,
        headSha,
        ancestorOk: ancRes.ok,
        allowEmptyDiff: args.includes("--allow-empty-diff"),
      });
      if (!changed.ok) {
        exitCode = 8;
        reason = changed.reason ?? "could not determine changed files";
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }
      changedFiles = changed.changedFiles.filter((f: string) => f !== "__smoke_no_diff__");

      // Run gitleaks + literal secret check before forwarding to Actor 2
      let secretFindings = 0;
      const trustedCfg = join(tmpDir, "gitleaks.toml");
      const baseCfgRes = await runCmd("git", ["-C", verifyClone, "show", `${base.baseSha}:.gitleaks.toml`], { timeoutMs: GIT_TIMEOUT_MS });
      Deno.writeTextFileSync(trustedCfg, gitleaksConfigWithFactoryRules(baseCfgRes.ok ? baseCfgRes.stdout : ""));
      const gl = await runCmd("gitleaks", [
        "detect", "--source", verifyClone, "--log-opts", `--diff-merges=first-parent ${base.baseSha}..refs/heads/${slugBranch}`,
        "--config", trustedCfg, "--gitleaks-ignore-path", "/dev/null", "--ignore-gitleaks-allow", "--no-banner",
      ], { timeoutMs: GITLEAKS_TIMEOUT_MS });
      const logRes = await runCmd("git", ["-C", verifyClone, "log", "--diff-merges=first-parent", "-p", "--text", "--format=%B", `${base.baseSha}..refs/heads/${slugBranch}`], { timeoutMs: GIT_TIMEOUT_MS });
      phase.signal.throwIfAborted();
      const literalLeak = !logRes.ok || textContainsSecret(logRes.stdout, [mr.runKey]);
      if (!gl.ok || literalLeak) secretFindings = 1;

      const gate = checkPublish({ changedFiles: changed.changedFiles, secretFindings, existingPr: null, targets: wf.targets });
      if (!gate.ok) {
        exitCode = 8;
        reason = gate.reason ?? "publish sanitization gate refused bundle";
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }

      verifiedBundle = join(tmpDir, "verified.bundle");
      const mkVer = await runCmd("git", ["-C", verifyClone, "bundle", "create", verifiedBundle, `main..refs/heads/${slugBranch}`], { timeoutMs: GIT_TIMEOUT_MS });
      if (!mkVer.ok) {
        exitCode = 8;
        reason = `verified delta bundle create failed: ${mkVer.stderr.trim()}`;
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }
    }

    // Actor 1 is no longer needed; close its proxy & delete Actor 1 + Secret before Actor 2 runs
    await proxyA.close();
    proxyA = null;
    const leaksA = await teardownActor(transport, profile, actorA);
    if (leaksA.length > 0) throw new Error(`Actor 1 teardown incomplete, refusing to start Actor 2: ${leaksA.join("; ")}`);
    createdActors.delete(actorA);
    // Its run key is revoked at the meter and its Secret removed: nothing past this point can call the model.
    if (meterWatch !== null) clearInterval(meterWatch);
    meterWatch = null;
    await endMeterRun(transport, profile, mr);
    await deleteRunKeySecret(transport, profile, mr);

    // Actor 2: verify, on the verify pool: no route at all, no Claude credential
    const verifyTimeoutMin = verifyDeadlineMin(wf.steps, verifyTimeoutFlagMin);
    phase.signal.throwIfAborted();
    newPhase();
    phase.signal.throwIfAborted();
    // The wait for a verify worker is bounded on its own (`admission.resumeWaitMin`); the verify deadline starts when the actor is up, so a wait never eats it.
    deadlineMs = Number.MAX_SAFE_INTEGER;
    deadlineMin = verifyTimeoutMin;
    progress("Actor 2 creating");
    // Before the actor is made (and after Claude's paid work): a free verify worker, waited for, never a failure found at the resume.
    const verifyRoom = await track(() => waitForCapacity(transport, profile, ["verify"], substrateCfg.admission.resumeWaitMin, progress));
    if (!verifyRoom.admitted) throw new Error(`no verify worker: ${verifyRoom.reasons.join("; ")}`);
    await track(() => createAndResumeActor({
      transport,
      profile,
      actorName: actorB,
      templateName: actorTemplateName(mr.runId, "verify"),
      injectCredential: false,
      role: "verify",
      signal: phase.signal,
      createdActors,
    }));
    deadlineMs = Date.now() + verifyTimeoutMin * 60_000;
    proxyB = await track(() => startActorProxy(transport, profile, substrateCfg.atespace, actorB, activeProxies));

    // Isolation is proven on the fresh Actor 2, before any bundle byte reaches it: code from Actor 1's bundle could otherwise
    // plant a curl config, a CA or a listener and forge the probe. The probe after the workflow stays as a second look.
    const isoPre = await runIsolationProbeSuite(proxyB.url, "verify");
    if (!isoPre.passed) {
      exitCode = 6;
      reason = `isolation failed before the bundle was uploaded: ${isoPre.failures.map((f) => f.name).join(", ")}`;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason, isolationFailures: isoPre.failures }), [mr.runKey]));
      return exitCode;
    }

    await actorUploadFile(proxyB.url, base.baseArchivePath, remoteBasePath, phase.signal);
    let setupCmd = [
      "set -eu",
      baseCloneStep,
    ].join(" && ");
    if (verifiedBundle) {
      await actorUploadFile(proxyB.url, verifiedBundle, "/work/verified.bundle", phase.signal);
      setupCmd += [
        "",
        "cd /work/repo",
        `git -c core.hooksPath=/dev/null fetch /work/verified.bundle ${shellQuote(slugBranch)}:refs/heads/${shellQuote(slugBranch)}`,
        `git -c core.hooksPath=/dev/null checkout ${shellQuote(slugBranch)}`,
      ].join(" && ");
    }
    const setupB = await actorRunProcess(proxyB.url, {
      command: setupCmd,
      cwd: "/work",
      timeoutMs: 120_000,
    }, { abortSignal: phase.signal });
    if (setupB.code !== 0) {
      exitCode = 6;
      reason = `Actor 2 git clone failed: ${setupB.stderr}`;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
      return exitCode;
    }

    progress("Actor 2 repo ready; checking the image's init, sayt version and toolchain pins");
    // The image holds one init, one sayt, one hatch-src lockfile and one set of toolchain pins; a stale image or a checkout with others fails here by name.
    const initB = await initFailure(proxyB.url, phase.signal);
    if (initB !== null) {
      exitCode = 6;
      reason = initB;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
      return exitCode;
    }
    const saytB = await saytVersionFailure(proxyB.url, phase.signal);
    if (saytB !== null) {
      exitCode = 6;
      reason = saytB;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
      return exitCode;
    }
    const depsB = await hatchDepsFailure(proxyB.url, phase.signal);
    if (depsB !== null) {
      exitCode = 6;
      reason = depsB;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
      return exitCode;
    }

    const stepResults: { name: string; ok: boolean; code: number; stderr: string; output: string; brief: string; durationMs: number }[] = [];
    for (const step of wf.steps) {
      const envPrefix = Object.entries(step.env as Record<string, string>).map(([k, v]) => `export ${k}=${shellQuote(v)}; `).join("");
      const t0 = Date.now();
      const r = await actorRunProcess(proxyB.url, {
        command: `export DENO_NO_UPDATE_CHECK=1; ${envPrefix}${step.cmd}`,
        cwd: "/work/repo",
        timeoutMs: step.timeoutMs,
      }, { abortSignal: phase.signal });
      // The test runner writes its failures to stdout: a failed step keeps the tail of both streams, redacted, not stderr alone.
      const output = r.code === 0 ? "" : shapeStepOutput({ stdout: r.stdout, stderr: r.stderr }, 4096, (t) => redactSecrets(t, [mr.runKey]));
      const brief = r.code === 0 ? "" : shapeStepOutput({ stdout: r.stdout, stderr: r.stderr }, 600, (t) => redactSecrets(t, [mr.runKey]));
      stepResults.push({ name: step.cmd, ok: r.code === 0, code: r.code ?? 1, stderr: r.stderr, output, brief, durationMs: Date.now() - t0 });
      progress(`gate step "${step.cmd.slice(0, 60)}" exit ${r.code} in ${Math.round((Date.now() - t0) / 1000)}s`);
      if (r.code !== 0) progress(`gate step "${step.cmd.slice(0, 60)}" failed; its output:\n${output}`);
      if (r.code !== 0) break;
    }
    // The head Actor 2 verified is the head the controller publishes: one more step, checked against the controller's own rev-parse.
    let actor2Head: string | null = null;
    if (headSha !== null && stepResults.every((s) => s.ok)) {
      const t0 = Date.now();
      const hr = await actorRunProcess(proxyB.url, { command: "git rev-parse HEAD", cwd: "/work/repo", timeoutMs: 60_000 }, { abortSignal: phase.signal });
      actor2Head = hr.code === 0 ? hr.stdout.trim() : null;
      const same = actor2Head === headSha;
      stepResults.push({ name: "git rev-parse HEAD (= verified head)", ok: same, code: same ? 0 : 1, stderr: same ? "" : `Actor 2 HEAD ${actor2Head} != verified ${headSha}`, output: same ? "" : `Actor 2 HEAD ${actor2Head} != verified ${headSha}`, brief: same ? "" : `Actor 2 HEAD ${actor2Head} != verified ${headSha}`, durationMs: Date.now() - t0 });
    }
    const wfSummary = evaluateWorkflowRun(stepResults);
    progress(`gate ${wfSummary.ok ? "passed" : "failed"}; running the isolation probes`);
    const isoSummary = await runIsolationProbeSuite(proxyB.url, "verify");
    progress(`isolation probes ${isoSummary.passed ? "passed" : "failed"}`);

    if (!wfSummary.ok || !isoSummary.passed) {
      exitCode = 6;
      const failParts: string[] = [];
      // The record cuts the reason at 2000 characters: the isolation verdict and the failed steps come first, the step output last, so the cut drops output.
      if (!isoSummary.passed) failParts.push(`isolation failed: ${isoSummary.failures.map((f) => f.name).join(", ")}`);
      if (!wfSummary.ok) failParts.push(`workflow failed: ${wfSummary.failedSteps.map((s) => `${s.name}(${s.code})`).join(", ")}`);
      const firstFailed = stepResults.find((x) => !x.ok);
      if (firstFailed) failParts.push(`last output of ${firstFailed.name.slice(0, 60)}:\n${firstFailed.brief}`);
      reason = failParts.join("; ");
      console.error(redactSecrets(JSON.stringify({
        key,
        exit: exitCode,
        reason,
        failedSteps: wfSummary.failedSteps.map((f) => ({ name: f.name, code: f.code })), // the output is in the progress line above, once
        isolationFailures: isoSummary.failures,
      }), [mr.runKey]));
      // Both actors go with this run, Claude's commits with them: keep them in the log (never pushed), diffstat then a bounded patch.
      if (verifyClone && headSha) {
        const range = `${base.baseSha}..refs/heads/${slugBranch}`;
        const gitIn = (...a: string[]) => runCmd("git", ["-C", verifyClone!, "-c", "core.hooksPath=/dev/null", ...a], { timeoutMs: GIT_TIMEOUT_MS });
        const st = await gitIn("diff", "--no-renames", "--stat=200", range).catch(() => null);
        const pa = await gitIn("log", "--diff-merges=first-parent", "-p", "--text", "--no-color", "--reverse", range).catch(() => null);
        progress(`verify failed; Claude's commits (${headSha}) kept here, not pushed:\n${shapeKeptWork({ stat: st?.stdout ?? "(diffstat unavailable)", patch: pa?.stdout ?? "(patch unavailable)" }, 65536, (t) => redactSecrets(t, [mr.runKey]))}`);
      }
      return exitCode;
    }

    // Publish (outside the sandbox, after verify): push the verified head from the controller's clone and open or update the PR.
    if (verifyClone && headSha && actor2Head === headSha) {
      // Its own phase and deadline: a hung git or gh is killed, and the verify deadline no longer counts.
      phase.signal.throwIfAborted();
      newPhase();
      phase.signal.throwIfAborted();
      deadlineMs = Date.now() + PUBLISH_BUDGET_MIN * 60_000;
      deadlineMin = PUBLISH_BUDGET_MIN;
      const toPublishing = await state.move("publishing");
      if (!toPublishing.ok) {
        exitCode = 6;
        reason = `the attempt ledger did not take publishing: ${toPublishing.message ?? toPublishing.state}`;
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
        return exitCode;
      }
      const pub = await publishVerified({
        repoDir, verifyClone, key, title: issueInfo.title, branch: slugBranch, verifiedHead: headSha, actor2Head,
        lastPushedHead: lastPushedHead(prior), noPublish, claudeToken: mr.runKey, changedFiles, targets: wf.targets, signal: phase.signal, onPushed: (h) => { pushedHead = h; },
        body: {
          attempt: attemptN, base: slugBranch, isolation: isoSummary.passed, costUsd, ledgerCostUsd, model,
          steps: stepResults.map((s) => ({ name: s.name, code: s.code, durationMs: s.durationMs })),
        },
      });
      prNumber = pub.pr;
      pushedHead = pub.pushedHead ?? pushedHead;
      published = pub.published;
      if (!pub.ok) {
        exitCode = 8;
        reason = phase.signal.aborted ? `${pub.reason} (${(phase.signal.reason as Error).message})` : pub.reason;
        console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason, head: headSha }), [mr.runKey]));
        return exitCode;
      }
    }

    exitCode = 0;
    reason = null;
    fin.stdout = JSON.stringify({
      key,
      repoKind,
      attempt: attemptN,
      exit: exitCode,
      costUsd,
      ledgerCostUsd,
      meter: meterSummary,
      session,
      head: headSha,
      pr: prNumber,
      pushedHead,
      published,
      steps: stepResults.map((s) => ({ name: s.name, exit: s.code, durationMs: s.durationMs })),
      changedFiles,
      placement,
      workflow: wfSummary,
      isolation: isoSummary,
    }, null, 2);
    return 0;
  } catch (err) {
    // A timeout only when the error is the phase's own abort (its PhaseAbort, or the AbortError a fetch raises for it): anything else is the real failure.
    const stopped = phase.signal.aborted && (err instanceof PhaseAbort || err === phase.signal.reason || (err as Error)?.name === "AbortError");
    if (stopped) {
      exitCode = 7;
      reason = String((phase.signal.reason as Error | undefined)?.message ?? phase.signal.reason ?? "evicted or timed out");
    } else {
      exitCode = actorGoneExit ?? (exitCode === 0 ? 6 : exitCode);
      reason = (err as Error).message;
    }
    ({ exit: exitCode, reason } = exitWithMeter({ exit: exitCode, reason, meterStop, aborted: stopped }));
    // A run that died after Claude started spent something, whatever ended it (PRONTO-3764): the meter's settled spend for the attempt is read
    // once more here, before the key goes, and stands in for the figure Claude's own result never gave. The watcher's last good figure is the
    // fallback when the meter cannot be asked now either.
    if (claudeStarted) {
      const failedStatus = await meterStatus(transport, profile, mr);
      costUsd = meterCostUsd(costUsd, failedStatus);
      if (costUsd === null && lastMeterSettled !== null) costUsd = lastMeterSettled;
    }
    // And the transcripts go out best effort: a kill leaves the snapshots, but a clean end still copies what the actor holds.
    if (claudeStarted && proxyA !== null) {
      await extractTranscriptsFromActor(proxyA.url, `factory-${key}-${attemptN}`, projectsDir)
        .catch((e) => console.error(`transcript extraction after the failure failed: ${redactSecrets((e as Error).message, [mr.runKey])}`));
      // And to the meter's ledger volume, as a clean end does: what the actor held when it ended is what the snapshots had not yet taken.
      await uploadTranscripts(state, join(projectsDir, `factory-${key}-${attemptN}`))
        .catch((e) => console.error(`transcript upload after the failure failed: ${redactSecrets((e as Error).message, [mr.runKey])}`));
    }
    console.error(redactSecrets(reason, [mr.runKey]));
    return exitCode;
  } finally {
    finalizing = true;
    try {
      const leaked = await cleanup();
      // A signal owns the record and the exit: wait here for it (it calls Deno.exit) rather than return and let the process end first.
      if (attemptRecorded) await new Promise(() => {});
      if (leaked.length > 0) {
        // A leaked actor or token Secret fails the run whatever the work did; the attempt records it.
        exitCode = LEAK_EXIT;
        reason = redactSecrets(`cleanup leaked ${leaked.length} resource(s): ${leaked.join("; ")}${reason ? ` (earlier: ${reason})` : ""}`, [mr.runKey]);
      }
      if (!attemptRecorded) {
        attemptRecorded = true;
        fin.code = exitCode;
        fin.reason = reason;
        fin.pr = prNumber;
        fin.published = published;
        await closeAttempt(exitCode, reason, attemptFields());
        if (!inCluster) try {
          const rdb = open(dbPath);
          recordAttempt(rdb, {
            key,
            n: attemptN,
            kind: "implement",
            started,
            ended: new Date().toISOString(),
            cap_usd: capDecision.cap,
            claude_cost_usd: costUsd,
            session,
            exit: exitCode,
            reason: reason ? redactSecrets(reason, [mr.runKey]) : null,
            pr: prNumber,
            head: headSha,
            pushed_head: pushedHead,
            claude_started: claudeStarted ? 1 : 0, model,
          });
          rdb.close();
        } catch (e) {
          console.error(redactSecrets(`could not record the attempt: ${(e as Error).message}`, [mr.runKey]));
        }
      }
      try { Deno.removeSync(tmpDir, { recursive: true }); } catch { /* best effort: the attempt and its output are already recorded */ }
    } finally {
      await closeStateTunnels();
      Deno.removeSignalListener("SIGINT", sigHandler);
      Deno.removeSignalListener("SIGTERM", sigHandler);
      // The Mac's local model lease goes back whichever way the run ended (PRONTO-3671); a signal path frees it too, and a holder
      // that dies without doing so frees the slot on its own (the lease's own rule).
      held.release?.();
    }
  }
}

/** Runs `kubectl <args>` with its output shown on this terminal (a log stream), on the Mac's kubectl or the VM's; resolves with its exit code and whether it printed anything.
 * `onChild` gets the process, so a signal can stop it; `onLine` sees each line of output (which is still printed) and may take its time (the stream waits for it). */
async function streamKubectl(
  transport: Transport,
  profile: string,
  args: string[],
  onChild: (c: Deno.ChildProcess) => void,
  onLine?: (line: string) => Promise<void> | void,
): Promise<{ code: number; lines: number }> {
  let child: Deno.ChildProcess;
  if (transport === "colima") {
    const cmdLine = [
      `export PATH="${vmToolPathPrefix(profile)}:$PATH"`,
      "[ -r /etc/profile.d/ate-spike.sh ] && . /etc/profile.d/ate-spike.sh",
      `exec kubectl ${args.map(shellQuote).join(" ")}`,
    ].join("; ");
    child = new Deno.Command("colima", { args: ["ssh", "--profile", profile, "--", "sh", "-c", cmdLine], clearEnv: true, env: childEnv(), stdin: "null", stdout: "piped", stderr: "inherit" }).spawn();
  } else {
    child = new Deno.Command("kubectl", { args, clearEnv: true, env: childEnv(), stdin: "null", stdout: "piped", stderr: "inherit" }).spawn();
  }
  onChild(child);
  let lines = 0;
  const reader = child.stdout.pipeThrough(new TextDecoderStream()).getReader();
  let rest = "";
  const feed = async (line: string) => {
    lines++;
    console.log(line);
    if (onLine) await onLine(line);
  };
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    rest += value;
    let nl: number;
    while ((nl = rest.indexOf("\n")) >= 0) {
      await feed(rest.slice(0, nl));
      rest = rest.slice(nl + 1);
    }
  }
  if (rest !== "") await feed(rest);
  return { code: (await child.status).code, lines };
}

/** The Job and its pods as JSON, or null for a Job that is gone. */
async function readJob(transport: Transport, profile: string, name: string): Promise<{ job: unknown; pods: unknown } | null> {
  const ns = substrateCfg.namespace;
  const job = await runKubectl(transport, profile, ["get", "job", name, "-n", ns, "--ignore-not-found", "-o", "json"], { timeoutMs: 30_000 });
  if (!job.ok) throw new Error(`could not read Job ${name}: ${job.stderr.trim()}`);
  if (job.stdout.trim() === "") return null;
  const pods = await runKubectl(transport, profile, ["get", "pods", "-n", ns, "-l", `job-name=${name}`, "-o", "json"], { timeoutMs: 30_000 });
  return { job: JSON.parse(job.stdout), pods: pods.ok ? JSON.parse(pods.stdout || "{}") : {} };
}

/** Command: `submit <KEY> [--repo <path>] [--repo-slug <owner/name>] [run's flags]`: renders and applies the controller Job (and the caps ConfigMap), follows its logs and exits
 * with the Job's exit code. A second submit for an issue whose controller still runs is refused (the Job's name is the issue's; the meter's run lock is the second line);
 * a finished Job of the same name is replaced. Ctrl-C detaches (the Job keeps running: `cancel <KEY>` ends it). */
async function cmdSubmit(key: string, args: string[]): Promise<number> {
  // The Mac's local model lease (PRONTO-3671) is released on every way out of submit, the early `return`s after it is taken included.
  const held: LeaseHolder = { release: null };
  return await withLease(held, (h) => submitFollow(key, args, h));
}

async function submitFollow(key: string, args: string[], held: LeaseHolder): Promise<number> {
  if (IN_CLUSTER) {
    console.error("submit runs on the Mac: the controller is what it submits");
    return 2;
  }
  const f = parseSubmitFlags(args);
  if (f.errors.length > 0) {
    for (const e of f.errors) console.error(`submit: ${e}`);
    return 2;
  }
  if (controllerImagePending()) {
    console.error("admit refused: the controller image is not built yet (factory/substrate.cue controllerJob.image); see factory/README.md, \"Controller image\"");
    return 3;
  }
  // The pinned image must be the checkout's code: the baked files' hash is recorded next to the pin (and as the image's label) when it is built.
  const here = sourceHash();
  if (here !== substrateCfg.controllerJob.sourceHash) {
    console.error(`admit refused: the controller image is stale: this checkout's baked files hash to ${here}, the pinned image was built from ${substrateCfg.controllerJob.sourceHash}; rebuild and re-pin it (factory/README.md, "Controller image")`);
    return 3;
  }
  const budget = runBudgetProblem(f.pass);
  if (budget !== null) {
    console.error(`admit refused: ${budget}`);
    return 3;
  }
  // The Mac's local model lease (PRONTO-3671), taken here — after the flags parse and before the Job is created, so a refusal moves no
  // board and spends nothing — and held by this process for as long as it follows the Job. `--dry-admit` creates no Job, so it takes
  // none (and its own narrow permissions could not run the helpers).
  let submitModel: string;
  try {
    submitModel = resolveImplementModel(flag(f.pass, "--model"));
  } catch (err) {
    console.error((err as Error).message);
    return 2;
  }
  const localSubmit = implementLocalOf(submitModel, substrateCfg);
  if (localSubmit !== null && !f.dryAdmit) {
    console.error(`submit: taking the local model lease (--model ${submitModel})`);
    // The Mac's own ledger knows the attempts a Mac run recorded (a cluster run's are the meter's, which this cannot read): best effort.
    let earlier: { kind?: string; model?: string | null; exit?: number | null }[] = [];
    try {
      const ldb = open(DEFAULT_DB);
      earlier = attemptsForKey(ldb, key);
      ldb.close();
    } catch { /* no ledger yet: no earlier local failure is known */ }
    const lease = await takeLocalLease(Deno.pid, localFailuresBefore(earlier, substrateCfg));
    if (!lease.ok) {
      console.error(`admit refused: ${lease.reason}`);
      return 3;
    }
    held.release = lease.release;
  }
  const repoDir = f.repo ?? Deno.cwd();
  let slug = f.repoSlug;
  if (slug === null) {
    const r = await runCmd("git", ["-C", repoDir, "remote", "get-url", "origin"]);
    slug = r.ok ? parseGithubRemote(r.stdout.trim()) : null;
    if (slug === null) {
      console.error(`submit: ${repoDir} has no GitHub origin; pass --repo-slug <owner/name>`);
      return 2;
    }
  }
  const [owner, repo] = slug.split("/");
  const profile = substrateCfg.vm.profile;
  const ns = substrateCfg.namespace;
  const name = controllerJobName(key);
  const loaded = await loadUnifiedConfig();
  if (!loaded.exists || !loaded.config) {
    console.error(`admit refused: missing ${USER_CONFIG_CUE}`);
    return 3;
  }
  const transport = await resolveKubeTransport(profile);
  if (!f.dryAdmit) {
    const refused = await admitDisk(profile);
    if (refused !== null) return refused;
  }

  // The board is read here (the controller cannot reach it): the issue's title and description reach the pod as the files of a ConfigMap, never as arguments.
  let issue: { title: string; description: string } | null = null;
  if (!f.dryAdmit) {
    try {
      issue = f.title !== null ? { title: f.title, description: f.description ?? "" } : await loadIssueDetails(key, repoDir, null, null);
    } catch (e) {
      console.error(`admit refused: ${(e as Error).message}`);
      return 3;
    }
  }

  const secretName = ghSecretManifest(owner, repo).metadata.name;
  const sec = await runKubectl(transport, profile, ["get", "secret", secretName, "-n", ns, "-o", "name", "--ignore-not-found"], { timeoutMs: 30_000 });
  if (!sec.ok || sec.stdout.trim() === "") {
    console.error(`admit refused: Secret ${ns}/${secretName} (the scoped GitHub token) does not exist; run substrate provision-gh-secret --repo ${slug}`);
    return 3;
  }
  const cm = await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: JSON.stringify(capsConfigMap(loaded.config)), timeoutMs: 30_000 });
  if (!cm.ok) {
    console.error(`could not apply the caps ConfigMap: ${cm.stderr.trim()}`);
    return 3;
  }

  const runId = crypto.randomUUID();
  const manifest = JSON.stringify(controllerJobManifest(key, runId, { repoSlug: slug, args: f.pass, issueFiles: issue !== null }));
  let created = await runKubectl(transport, profile, ["create", "-f", "-"], { stdinText: manifest, timeoutMs: 60_000 });
  if (!created.ok && /AlreadyExists|already exists/i.test(created.stderr)) {
    const step = submitStep((await readJob(transport, profile, name))?.job ?? null);
    if (step.action === "refuse") {
      console.error(`admit refused: ${step.reason}`);
      return 3;
    }
    if (step.action === "replace") {
      const del = await runKubectl(transport, profile, ["delete", "job", name, "-n", ns, "--ignore-not-found", "--wait=true", "--timeout=120s"], { timeoutMs: 150_000 });
      if (!del.ok) {
        console.error(`could not remove the finished Job ${name}: ${del.stderr.trim()}`);
        return 3;
      }
    }
    created = await runKubectl(transport, profile, ["create", "-f", "-"], { stdinText: manifest, timeoutMs: 60_000 });
    if (!created.ok && /AlreadyExists|already exists/i.test(created.stderr)) {
      console.error(`admit refused: ${name} was created by another submit meanwhile: one controller per issue`);
      return 3;
    }
  }
  if (!created.ok) {
    console.error(`could not create the Job ${name}: ${created.stderr.trim()}`);
    return 3;
  }
  const endJob = () => runKubectl(transport, profile, ["delete", "job", name, "-n", ns, "--ignore-not-found", "--wait=false"], { timeoutMs: 30_000 });
  if (issue !== null) {
    // Owned by the Job (so it goes with it); the pod's volume waits for it.
    const uid = await runKubectl(transport, profile, ["get", "job", name, "-n", ns, "-o", "jsonpath={.metadata.uid}"], { timeoutMs: 30_000 });
    const put = uid.ok && uid.stdout.trim() !== ""
      ? await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: JSON.stringify(issueConfigMap(key, issue.title, issue.description, { name, uid: uid.stdout.trim() })), timeoutMs: 30_000 })
      : uid;
    if (!put.ok) {
      console.error(`could not make the issue ConfigMap: ${put.stderr.trim()}`);
      await endJob();
      return 3;
    }
  }
  console.error(`submit: Job ${ns}/${name} created (run ${runId})`);

  // The board moves once the controller says it holds the issue's lock (as `run` moves it once it holds the lock), not when the Job is merely created: a pod that is refused
  // admission (exit 3) never touched the board. When Plane's shared breaker is open the move waits it out and asks again (boardMoveVerdict, at most a few minutes); a refusal that is
  // not Plane's, or a Plane that stays down, ends the Job, and the follow loop below ends with it (`board.ended`).
  let boardMoved = f.dryAdmit;
  // How the board move ended, as the controller's gate reads it: "moved", "lost" (another session holds the issue), "failed".
  let boardState: "moved" | "lost" | "failed" | null = null;
  const board: { ended: { code: number } | null } = { ended: null };
  let logs: Deno.ChildProcess | null = null;
  let detached = false;
  const endedCode = (): number | null => board.ended?.code ?? null;
  const tell = async (v: "moved" | "lost" | "failed") => {
    boardState = v;
    if (issue === null) return;
    const patch = await runKubectl(transport, profile, ["patch", "configmap", issueConfigMapName(key), "-n", ns, "--type", "merge", "-p", JSON.stringify({ data: { board: v } })], { timeoutMs: substrateCfg.controllerJob.patchTimeoutS * 1000 }).catch((e) => ({ ok: false, stderr: String(e) }));
    if (!patch.ok) console.error(`submit: could not tell the controller the board move ${v}: ${patch.stderr.trim()}`);
  };
  // Runs beside the log feed (never awaited by it), so Ctrl-C works while it waits; real time counts against the wait, the command's own too.
  const moveBoard = async () => {
    if (boardMoved) return;
    boardMoved = true;
    const planeEnv: Record<string, string> = {};
    // The breaker file the child writes is the one read here: the same directory and timeout reach both.
    for (const n of ["PLANE_API_KEY", "PLANE_TOKEN", "PLANE_BASE_URL", "PLANE_WORKSPACE_SLUG", "PLANE_CALLS_DIR", "PLANE_TIMEOUT_MS"]) {
      const v = Deno.env.get(n);
      if (v !== undefined) planeEnv[n] = v;
    }
    const began = Date.now();
    let tries = 0;
    const endWith = async (why: "lost" | "failed") => {
      await tell(why);
      await endJob();
      board.ended = { code: BOARD_MOVE_EXIT };
      try { logs?.kill("SIGTERM"); } catch { /* already ended */ }
    };
    const claimingStart = () => runCmd(join(REPO_ROOT, "bin", "pronto-devflow"), ["start", repoDir, key, "--claim", "--session", `factory-${runId}`], { env: planeEnv, timeoutMs: substrateCfg.controllerJob.devflowTimeoutS * 1000 }).catch((e) => ({ ok: false, code: 3, stdout: "", stderr: String(e) }));
    for (;;) {
      // A claiming start: the issue is ours only while its latest claim names this run's session, so a retry after a cut is safe and another session's pull is "lost".
      const st = await claimingStart();
      if (st.ok) {
        await tell("moved");
        return;
      }
      if (detached) return;
      if (boardMoveOutcome(st) === "lost") {
        console.error(`devflow start ${key} lost: ${st.stdout.trim() || st.stderr.trim()}; ending the Job`);
        await endWith("lost");
        return;
      }
      tries++;
      const verdict = boardMoveVerdict({ stderr: st.stderr, downUntil: await downUntil(callsDir()), now: Date.now(), waitedMs: Date.now() - began, tries });
      if (verdict.action === "retry") {
        console.error(`devflow start ${key}: ${verdict.reason}; asking again in ${Math.round(verdict.waitMs / 1000)} s`);
        await new Promise((r) => setTimeout(r, verdict.waitMs));
        if (detached) return;
        continue;
      }
      console.error(`devflow start ${key} failed: ${[st.stderr.trim(), st.stdout.trim()].filter((t) => t !== "").join(" | ")}; ${verdict.reason}`);
      // A call that timed out (or failed for a reason that is not Plane's) may still have moved the issue: ask once more with the same session. Its claim on an Implementing issue
      // answers started, so a move that landed is "moved", another session's is "lost"; only then is it failed.
      const again = await claimingStart();
      if (again.ok) {
        console.error(`devflow start ${key}: the move had landed; the issue is Implementing under this run`);
        await tell("moved");
        return;
      }
      if (boardMoveOutcome(again) === "lost") {
        console.error(`devflow start ${key} lost: ${again.stdout.trim() || again.stderr.trim()}; ending the Job`);
        await endWith("lost");
        return;
      }
      console.error(`devflow start ${key} failed again: ${[again.stderr.trim(), again.stdout.trim()].filter((t) => t !== "").join(" | ")}; ending the Job`);
      await endWith("failed");
      return;
    }
  };

  // Follow it: its logs (the controller's own progress lines and final JSON), then the Job's verdict.
  const onSig = () => {
    detached = true;
    try { logs?.kill("SIGTERM"); } catch { /* already ended */ }
  };
  Deno.addSignalListener("SIGINT", onSig);
  Deno.addSignalListener("SIGTERM", onSig);
  let exhausted = false;
  let prSeen = false;
  const onLine = (line: string) => {
    const refusal = parseRefusal(line);
    if (refusal !== null && (refusal.reason === "attempt-limit" || refusal.reason === "issue-cap")) exhausted = true;
    if (publishedLine(line)) prSeen = true;
    if (line.startsWith(ADMITTED_MARKER)) moveBoard().catch((e) => console.error(`submit: the board move failed: ${(e as Error).message}`));
  };
  const followed = await (async (): Promise<number> => {
  try {
    const startBy = Date.now() + substrateCfg.controllerJob.podStartTimeoutS * 1000;
    let streamed = false;
    let printed = 0;
    for (;;) {
      { const e = endedCode(); if (e !== null) return e; }
      if (detached) break;
      const seen = await readJob(transport, profile, name);
      const out = jobOutcome(seen?.job, seen?.pods);
      const pods = ((seen?.pods as { items?: unknown[] } | null)?.items ?? []).length;
      if (out.done) {
        // A stream that never ran or broke before the end: what the pod logged is read once, whole, if nothing was printed yet.
        // (A busy VM can refuse a `kubectl logs` for want of inotify instances: it is tried a few times.)
        for (let tries = 0; !streamed && printed === 0 && tries < 4 && !detached; tries++) {
          const r = await streamKubectl(transport, profile, ["logs", `job/${name}`, "-n", ns], (c) => { logs = c; }, onLine);
          printed += r.lines;
          if (r.code === 0 || endedCode() !== null) break;
          await new Promise((res) => setTimeout(res, 2000));
        }
        console.error(`submit: Job ${name} finished: exit ${out.code}${out.reason ? ` (${out.reason})` : ""}`);
        return out.code ?? 6;
      }
      if (streamed) {
        // The stream ended cleanly: the pod is gone or going; the Job's condition lands a moment later.
        await new Promise((r) => setTimeout(r, 1000));
        continue;
      }
      if (pods === 0) {
        if (Date.now() > startBy) {
          console.error(`submit: the Job ${name} has no pod after ${substrateCfg.controllerJob.podStartTimeoutS} s; deleting it`);
          await endJob();
          return 6;
        }
        await new Promise((r) => setTimeout(r, 2000));
        continue;
      }
      const r = await streamKubectl(
        transport, profile,
        ["logs", "-f", `job/${name}`, "-n", ns, `--pod-running-timeout=${substrateCfg.controllerJob.podStartTimeoutS}s`, ...(printed > 0 ? ["--since=5s"] : [])],
        (c) => { logs = c; },
        onLine,
      );
      printed += r.lines;
      { const e = endedCode(); if (e !== null) return e; }
      if (detached) break;
      if (r.code === 0) {
        streamed = true;
        continue;
      }
      // The pod never started (an image that cannot be pulled, a Secret that cannot be mounted): say why, and end the Job.
      if (printed === 0 && Date.now() > startBy) {
        const ev = await runKubectl(transport, profile, ["get", "events", "-n", ns, "--field-selector", `involvedObject.kind=Pod`, "--sort-by=.lastTimestamp", "-o", "custom-columns=REASON:.reason,MESSAGE:.message", "--no-headers"], { timeoutMs: 30_000 });
        console.error(`submit: the controller pod did not start within ${substrateCfg.controllerJob.podStartTimeoutS} s; recent pod events:\n${ev.stdout.trim().split("\n").slice(-6).join("\n")}`);
        await endJob();
        return 6;
      }
      await new Promise((r) => setTimeout(r, 2000));
    }
    // The lease is this process's, and it is leaving: the Job's controller goes on writing code on the Mac with no slot held, so a
    // second local run could start beside it. Known gap, not fixed here: the lease would have to outlive the follower.
    if (localSubmit !== null) {
      console.error(`submit: detached, so the local model lease (${submitModel}) is released while the Job still runs: another local run may start beside it`);
    }
    console.error(`submit: detached; Job ${name} keeps running (substrate cancel ${key} ends it)`);
    return 130;
  } finally {
    Deno.removeSignalListener("SIGINT", onSig);
    Deno.removeSignalListener("SIGTERM", onSig);
  }
  })();

  // A run that ended non-zero after this submit moved the board leaves the issue Implementing with nothing working on it, so it goes back to Backlog, but only when the run published no PR
  // and the issue is still Implementing under this session's claim (`--if-claimed-by`: another session's pull since is not undone). A refusal for the attempt limit or the issue cap never moved
  // the board: the issue stays where it is and is only labelled `no-factory`, so a pull does not hand it back at once. Neither changes the exit code (a failed board call is logged).
  const failedRun = followed !== 0 && followed !== 130 && boardState !== "lost" && !f.dryAdmit;
  const backlog = failedRun && backlogMoveAllowed({ boardState, prSeen });
  const label = failedRun && exhausted && boardState === null;
  if (backlog || label) {
    const devflow = join(REPO_ROOT, "bin", "pronto-devflow");
    const planeEnv: Record<string, string> = {};
    for (const n of ["PLANE_API_KEY", "PLANE_TOKEN", "PLANE_BASE_URL", "PLANE_WORKSPACE_SLUG", "PLANE_CALLS_DIR", "PLANE_TIMEOUT_MS"]) {
      const v = Deno.env.get(n);
      if (v !== undefined) planeEnv[n] = v;
    }
    const calls: string[][] = [];
    if (backlog) calls.push(["move", repoDir, key, "Backlog", "--why", `factory exit ${followed}: the run failed`, "--if-claimed-by", `factory-${runId}`]);
    if (label) calls.push(["label", repoDir, key, "no-factory"]);
    for (const a of calls) {
      const r = await runCmd(devflow, a, { env: planeEnv, timeoutMs: substrateCfg.controllerJob.devflowTimeoutS * 1000 }).catch((e) => ({ ok: false, stdout: "", stderr: String(e) }));
      if (!r.ok) console.error(`submit: devflow ${a[0]} ${key} failed: ${[r.stderr.trim(), r.stdout.trim()].filter((t) => t !== "").join(" | ")}`);
      else if (r.stdout.trim() !== "") console.error(`submit: devflow ${a[0]} ${key}: ${r.stdout.trim()}`);
    }
  }
  return followed;
}

/** Command: `revoke-controller`: takes the controller's SPIFFE ID out of atenet-router's allow-list again (what `up` added; idempotent). The Job's RBAC and the atespace's access
 * policy stay (they grant nothing without a Job); the router restarts when it changes. */
async function cmdRevokeController(): Promise<number> {
  const profile = substrateCfg.vm.profile;
  const transport = await resolveKubeTransport(profile);
  const r = substrateCfg.controllerJob.router;
  const dep = await runKubectl(transport, profile, ["-n", r.namespace, "get", "deployment", r.deployment, "-o", "json"]);
  if (!dep.ok) {
    console.error(`failed to read Deployment ${r.deployment}: ${dep.stderr.trim()}`);
    return 1;
  }
  const allow = routerAllowPatch(JSON.parse(dep.stdout), substrateCfg, { remove: true });
  if (allow.changed) {
    const patched = await runKubectl(transport, profile, ["-n", r.namespace, "patch", "deployment", r.deployment, "--type=json", "-p", JSON.stringify(allow.patch)]);
    if (!patched.ok) {
      console.error(`failed to patch Deployment ${r.deployment}: ${patched.stderr.trim()}`);
      return 1;
    }
    const wait = await runKubectl(transport, profile, ["-n", r.namespace, "rollout", "status", `deployment/${r.deployment}`, "--timeout=180s"]);
    if (!wait.ok) {
      console.error(`${r.deployment} rollout failed: ${wait.stderr.trim()}`);
      return 1;
    }
  }
  console.log(JSON.stringify({ ok: true, routerAllow: allow.changed ? "removed" : "absent" }));
  return 0;
}

/** Command: `cancel <KEY>`: deletes the issue's controller Job; its pod is told to stop (SIGTERM: it tears down its actors and closes its attempt as interrupted). */
async function cmdCancel(key: string): Promise<number> {
  const profile = substrateCfg.vm.profile;
  const transport = await resolveKubeTransport(profile);
  const name = controllerJobName(key);
  const del = await runKubectl(transport, profile, ["delete", "job", name, "-n", substrateCfg.namespace, "--ignore-not-found", "--wait=true", "--timeout=180s"], { timeoutMs: 200_000 });
  if (!del.ok) {
    console.error(`could not delete Job ${name}: ${del.stderr.trim()}`);
    return 1;
  }
  console.log(JSON.stringify({ ok: true, job: name }));
  return 0;
}

/** Whatever the work or the probe said, a teardown that left something behind is LEAK_EXIT. */
function failOnLeaks(code: number): number {
  return leakedCount > 0 ? LEAK_EXIT : code;
}

export async function main(args: string[]): Promise<number> {
  const [verb, ...rest] = args;
  if (verb === "status") return await cmdStatus();
  if (verb === "up") return await cmdUp();
  if (verb === "revoke-controller") return await cmdRevokeController();
  if (verb === "provision-secret") return await cmdProvisionSecret();
  if (verb === "provision-gh-secret") return await cmdProvisionGhSecret(rest);
  if (verb === "check-token") return await cmdCheckToken(rest);
  if (verb === "verify-isolation") return failOnLeaks(await cmdVerifyIsolation());
  if (verb === "registry-gc") return await cmdRegistryGc(rest);
  if (verb === "submit" || verb === "cancel") {
    const [key, ...subRest] = rest;
    if (!key || !/^[A-Z]+-\d+$/i.test(key)) {
      console.error(`usage: pronto-factory substrate ${verb} <KEY>${verb === "submit" ? " [--repo <path>] [--repo-slug <owner/name>] [--cap <usd>] [--title <t>] [--description <d>] [--dry-admit] [--dry-lock] [--timeout-min <n>] [--verify-timeout-min <n>] [--no-publish]" : ""}`);
      return 2;
    }
    return verb === "submit" ? await cmdSubmit(key.toUpperCase(), subRest) : await cmdCancel(key.toUpperCase());
  }
  if (verb === "run") {
    const [key, ...runRest] = rest;
    if (!key || !/^[A-Z]+-\d+$/i.test(key)) {
      console.error("usage: pronto-factory substrate run <KEY> [--repo <path>] [--cap <usd>] [--ledger-db <path>] [--projects-dir <path>] [--title <t>] [--description <d>] [--dry-admit] [--timeout-min <n>] [--verify-timeout-min <n>] [--from-head] [--no-publish]");
      return 2;
    }
    return failOnLeaks(await cmdRun(key.toUpperCase(), runRest));
  }
  console.error("usage: pronto-factory substrate status|up|revoke-controller|provision-secret|provision-gh-secret|check-token|verify-isolation|registry-gc [--dry-run]|run <KEY> [options]|submit <KEY> [options]|cancel <KEY>");
  return 2;
}

if (import.meta.main) Deno.exit(await main(Deno.args));
