// Multi-node Agent Substrate (ate.dev) CLI & orchestrator for pronto-factory.
// Subcommands: status | up | provision-secret | provision-gh-secret | run <KEY> | verify-isolation
// Pure planning, manifest generation, and verdicts live in factory/substrate.js.
import { dirname, join } from "node:path";
import { boardOf, devflowOf } from "../devflow/spec.ts";
import { dayOf } from "./ledger.js";
import { meter as meterRules } from "./meter.js";
import { attemptsForKey, importAll, open, recordAttempt, sessionListUsd, spendForCaps, walk } from "./ledger.ts";
import { StateClient } from "./state.ts";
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
  admitByCapacity,
  actorPlacementProblem,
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
  secretDeleteSucceeded,
  evaluateWorkflowRun,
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
  SETUP_BUDGET_MIN,
  substrate as substrateCfg,
  tokenMarginMs,
  workerPoolManifest,
} from "./substrate.js";
import { ghKeychainService, annotationClearTolerated, ghSecretManifest, secretAnnotationClearArgs, secretApplyArgs, verifyDeadlineMin } from "./publish.js";
import { checkTokenCapabilities } from "./ghtoken.ts";
import { publishVerified } from "./publish.ts";
import { listColimaVms, readMacMemory, vmUp } from "./vm.ts";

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

/** Detects whether `kubectl ate` is available directly on macOS or must run inside the Colima VM. */
export async function resolveKubeTransport(profile: string): Promise<"host" | "colima"> {
  const direct = await runCmd("kubectl", ["ate", "--version"], { timeoutMs: 8000 });
  if (direct.ok) {
    const nodes = await runCmd("kubectl", ["get", "nodes", "--request-timeout=5s"], { timeoutMs: 8000 });
    if (nodes.ok) return "host";
  }
  const vmCheck = await runCmd("colima", [
    "ssh", "--profile", profile, "--",
    "sh", "-c",
    `export PATH="${vmToolPathPrefix(profile)}:$PATH"; [ -r /etc/profile.d/ate-spike.sh ] && . /etc/profile.d/ate-spike.sh; kubectl ate --version >/dev/null && kubectl get nodes >/dev/null`,
  ], { timeoutMs: 12_000 });
  if (vmCheck.ok) return "colima";
  throw new Error(`cluster unavailable both locally and inside Colima profile '${profile}'`);
}

const KUBECTL_DEFAULT_TIMEOUT_MS = 180_000;

async function runKubectl(
  transport: "host" | "colima",
  profile: string,
  args: string[],
  optsIn: { stdinText?: string; timeoutMs?: number } = {},
) {
  // A hung kubectl must not outlast the run's setup budget: every call has a timeout.
  const opts = { ...optsIn, timeoutMs: optsIn.timeoutMs ?? KUBECTL_DEFAULT_TIMEOUT_MS };
  if (transport === "host") {
    return await runCmd("kubectl", args, opts);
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
  transport: "host" | "colima",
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
  transport: "host" | "colima",
  profile: string,
  atespace: string,
  actorName: string,
  activeProxies: Set<ProxyHandle>,
  timeoutMs = 120_000,
): Promise<ProxyHandle> {
  const port = allocateLoopbackPort();
  return startTunnel(transport, profile, ["ate", "proxy", "actor", actorName, `${port}:8080`, "-a", atespace], port, async (url) => {
    const r = await fetch(`${url}/readyz`, { signal: AbortSignal.timeout(2000) });
    await r.body?.cancel();
    return r.ok;
  }, `actor ${actorName} /readyz`, activeProxies, timeoutMs);
}

/** `kubectl port-forward` to the meter's state port (never through the actors' route: the Mac is the controller here), up once any HTTP answer comes back. */
export function startMeterTunnel(transport: "host" | "colima", profile: string, activeProxies: Set<ProxyHandle>): Promise<ProxyHandle> {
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

/** Dispatches async `POST /process` and polls `GET /process/:id` so long commands avoid `atenet-router`'s 5-min idle timeout. */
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
  for (;;) {
    if (opts.abortSignal?.aborted) {
      const why = opts.abortSignal.reason;
      throw why instanceof Error ? why : new Error(String(why ?? "aborted"));
    }
    const pollResp = await fetch(`${proxyUrl}/process/${encodeURIComponent(jobId)}`, {
      signal: transferSignal(opts.abortSignal, 15_000),
    });
    const pollText = await pollResp.text();
    if (!pollResp.ok) {
      throw new Error(`GET /process/${jobId} failed (${pollResp.status}): ${pollText}`);
    }
    const status = JSON.parse(pollText) as ActorProcessResult;
    if (status.status !== "running") return status;
    await new Promise((r) => setTimeout(r, pollMs));
  }
}

async function ensureNamespaceAndAtespace(transport: "host" | "colima", profile: string) {
  const nsJson = JSON.stringify({
    apiVersion: "v1",
    kind: "Namespace",
    metadata: { name: substrateCfg.namespace },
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
async function provisionClaudeSecret(transport: "host" | "colima", profile: string, token: string) {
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
async function settlePending(pending: Promise<unknown> | null, ms = 30_000): Promise<boolean> {
  if (!pending) return true;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const settled = await Promise.race([pending.then(() => true, () => true), new Promise<boolean>((r) => { timer = setTimeout(() => r(false), ms); })]);
  clearTimeout(timer);
  return settled;
}

/** Deletes an actor's egress policy then the actor; returns what leaked (empty when both are confirmed gone). */
async function teardownActor(transport: "host" | "colima", profile: string, actor: string): Promise<string[]> {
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

export function newMeterRun(): MeterRun {
  return { runId: crypto.randomUUID(), runKey: newRunKey(crypto.getRandomValues(new Uint8Array(substrateCfg.runKeys.keyBytes))), secretCreated: false, registered: false, tunnel: null, tunnels: null, reopens: 0, token: null };
}

/** A projected token of the controller's ServiceAccount for the state API's audience (`kubectl create token`), kept for half its life. */
async function controllerToken(transport: "host" | "colima", profile: string, mr: MeterRun): Promise<string> {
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
export async function meterCall(transport: "host" | "colima", profile: string, mr: MeterRun, method: string, path: string, body?: unknown): Promise<{ status: number; json: unknown; bytes: Uint8Array }> {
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
  transport: "host" | "colima",
  profile: string,
  mr: MeterRun,
  reg: { issue: string; caps: { attempt: number; issue: number; week: number } },
  tunnels: Set<ProxyHandle>,
) {
  mr.secretCreated = true;
  mr.tunnels = tunnels;
  const created = await runKubectl(transport, profile, runKeySecretCreateArgs(mr.runId), { stdinText: mr.runKey, timeoutMs: 20_000 });
  if (!created.ok) throw new Error(`could not create the run key Secret: ${redactSecrets(created.stderr.trim(), [mr.runKey])}`);
  mr.tunnel ??= await startMeterTunnel(transport, profile, tunnels);
  const body = meterRegistration({ runId: mr.runId, issue: reg.issue, key: mr.runKey, caps: reg.caps });
  mr.registered = true;
  const res = await meterCall(transport, profile, mr, "POST", "/v1/runs", body);
  if (res.status !== 201) {
    mr.registered = false;
    throw new Error(`the meter refused the run registration (${res.status}): ${redactSecrets(JSON.stringify(res.json), [mr.runKey])}`);
  }
}

/** The run's state at the meter, or null when the meter does not answer (the next poll asks again). */
async function meterStatus(transport: "host" | "colima", profile: string, mr: MeterRun): Promise<Record<string, unknown> | null> {
  try {
    const res = await meterCall(transport, profile, mr, "GET", `/v1/runs/${mr.runId}`);
    return res.status === 200 ? res.json as Record<string, unknown> : null;
  } catch {
    return null;
  }
}

/** Revokes the run's key at the meter (its calls stay in the ledger), then closes the tunnel. A failure is logged, not a leak: the Secret that
 * held the key is deleted next, so nothing is left that could present it. */
async function endMeterRun(transport: "host" | "colima", profile: string, mr: MeterRun) {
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
async function deleteRunKeySecret(transport: "host" | "colima", profile: string, mr: MeterRun) {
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
async function liveRunIds(transport: "host" | "colima", profile: string): Promise<string[] | null> {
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
async function sweepRunKeys(transport: "host" | "colima", profile: string, live: string[]): Promise<string[]> {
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
async function meterReady(transport: "host" | "colima", profile: string): Promise<string | null> {
  if (meterImagePending()) return "the meter's image is not built yet (factory/meter.cue deploy.image); see factory/README.md";
  const d = meterRules.deploy;
  const dep = await runKubectl(transport, profile, ["get", "deployment", d.name, "-n", d.namespace, "-o", "jsonpath={.status.availableReplicas}"], { timeoutMs: 20_000 });
  if (!dep.ok || Number(dep.stdout.trim() || 0) < 1) return `the meter is not available (kubectl get deployment ${d.name}: ${dep.ok ? "no replica ready" : dep.stderr.trim()}); run substrate up`;
  const sec = await runKubectl(transport, profile, ["get", "secret", d.claudeSecret.name, "-n", d.claudeSecret.namespace, "-o", "name", "--ignore-not-found"], { timeoutMs: 20_000 });
  if (!sec.ok || sec.stdout.trim() === "") return `Secret ${d.claudeSecret.namespace}/${d.claudeSecret.name} (the Claude token the meter holds) does not exist; run substrate provision-secret`;
  return null;
}

/** Creates a run's ActorTemplates, one per role (`fa-<runId>-implement`, `fa-<runId>-verify`). Each name is added to `created` before its create, so a create that
 * landed but reported an error is still deleted at teardown. A name is never reused (run ids are UUIDs): nothing is recreated, nothing is left for a live actor to block. */
async function createRunTemplates(transport: "host" | "colima", profile: string, runId: string, created: Set<string>) {
  for (const role of ["implement", "verify"] as const) {
    const manifest = actorTemplateManifest(runId, role, substrateCfg);
    created.add(manifest.metadata.name);
    const res = await runKubectl(transport, profile, ["ate", "create", "actor-template", "-f", "-"], { stdinText: JSON.stringify(manifest) });
    if (!res.ok) throw new Error(`failed to create actor-template ${manifest.metadata.name}: ${res.stderr.trim()}`);
  }
}

/** Deletes a run's ActorTemplates (after its actors are gone); the names it could not confirm gone are returned as leaks. */
async function deleteRunTemplates(transport: "host" | "colima", profile: string, created: Set<string>): Promise<string[]> {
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
async function sweepRunTemplates(transport: "host" | "colima", profile: string, live: string[]): Promise<string[]> {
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
async function sweepLeftovers(transport: "host" | "colima", profile: string, say: (line: string) => void) {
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

async function checkWorkerPoolsReady(transport: "host" | "colima", profile: string) {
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
  transport: "host" | "colima";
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
async function listActors(transport: "host" | "colima", profile: string): Promise<unknown> {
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

/** Admission by capacity for `roles`: waits (looking every `admission.pollMs`, `say` each time) while a role has no free worker, up to `maxWaitMin`. */
async function waitForCapacity(transport: "host" | "colima", profile: string, roles: string[], maxWaitMin: number, say: (l: string) => void) {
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
async function checkClusterConfig(transport: "host" | "colima", profile: string): Promise<string | null> {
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
async function prepareRepoBundle(repoDir: string, outBundle: string, tmpDir: string, fromHead = false) {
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
    await runCmd("git", ["-C", seedDir, "-c", "core.hooksPath=/dev/null", "fetch", "--no-tags", repoDir, "refs/remotes/origin/main:refs/heads/main"]).catch(() => {});
    const fetchOrigin = await runCmd("git", ["-C", seedDir, "-c", "core.hooksPath=/dev/null", "fetch", "--no-tags", originUrl, "+refs/heads/main:refs/heads/main"]);
    if (!fetchOrigin.ok) throw new Error(`git fetch origin main failed: ${fetchOrigin.stderr.trim()}`);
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

async function extractTranscriptsFromActor(proxyUrl: string, destName: string, projectsDir = DEFAULT_PROJECTS, signal?: AbortSignal) {
  const listRes = await actorRunProcess(proxyUrl, {
    command: [
      "deno",
      "eval",
      "--no-config",
      `const out = [];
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
console.log(JSON.stringify(out));`,
    ],
    cwd: "/work",
    timeoutMs: 30_000,
  }, { abortSignal: signal });
  if (listRes.code !== 0) return 0;
  let entries: { path: string; rel: string; isFile: boolean; isSymlink: boolean; size: number }[] = [];
  try {
    entries = JSON.parse(listRes.stdout.trim());
  } catch {
    return 0;
  }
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
  let transport: "host" | "colima" | null = null;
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
async function applyRegistry(transport: "host" | "colima", profile: string) {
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
async function applyAteletRegistry(transport: "host" | "colima", profile: string) {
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
async function applyMeter(transport: "host" | "colima", profile: string): Promise<"applied" | "pending"> {
  if (meterImagePending()) {
    console.error("meter: image not built yet (factory/meter.cue deploy.image is the placeholder); not applied");
    return "pending";
  }
  const res = await runKubectl(transport, profile, ["apply", "-f", "-"], { stdinText: JSON.stringify({ apiVersion: "v1", kind: "List", items: meterManifests() }) });
  if (!res.ok) throw new Error(`failed to apply the meter: ${res.stderr.trim()}`);
  return "applied";
}

/** Command: `up` */
async function cmdUp(): Promise<number> {
  const profile = substrateCfg.vm.profile;
  const vms = await listColimaVms(["factory", profile]);
  if (vms.foreignRunning.length > 0) {
    console.error(`foreign Colima VM running (${vms.foreignRunning.join(", ")})`);
    return 3;
  }
  if (!vms.ownRunning.includes(profile)) {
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
  };
  for (const step of upOrder(substrateCfg)) await steps[step]();
  await sweepLeftovers(transport, profile, (l) => console.error(l));
  console.log(JSON.stringify({ ok: true, nodes, workerPools: poolStatus, meter: meterApplied }, null, 2));
  return 0;
}

/** Command: `check-token`: refuses an expired or soon-expiring Claude credential in seconds; bin/pronto-factory runs it before the slot wait. */
async function cmdCheckToken(args: string[]): Promise<number> {
  const str = flag(args, "--timeout-min");
  const timeoutMin = str !== null ? Number(str) : 45;
  if (!Number.isFinite(timeoutMin) || timeoutMin <= 0) {
    console.error(`invalid --timeout-min value: ${str}`);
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
  const token = await readClaudeToken();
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
    if (!await settlePending(pending)) {
      const msg = "create still in flight at teardown";
      console.error(`LEAK: ${msg}`);
      remaining.push(msg);
    }
    for (const p of [...activeProxies]) await p.close().catch(() => {});
    for (const a of [...createdActors]) {
      const leaks = await teardownActor(transport, profile, a);
      if (leaks.length === 0) createdActors.delete(a);
      else for (const l of leaks) { console.error(`LEAK: ${l}`); remaining.push(l); }
    }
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

/** The one final outcome of a run, set after cleanup and the ledger record: the printed JSON, the process exit and the ledger agree. */
type RunFinal = { code?: number; reason?: string | null; stdout?: string };

/** Command: `run <KEY>` */
async function cmdRun(key: string, args: string[]): Promise<number> {
  const fin: RunFinal = {};
  const early = await runAttempt(key, args, fin);
  if (fin.code === undefined) return early;
  if (fin.code === 0 && fin.stdout) console.log(fin.stdout);
  else if (fin.code !== early) console.error(JSON.stringify({ key, exit: fin.code, reason: fin.reason ?? null }));
  return fin.code;
}

async function runAttempt(key: string, args: string[], fin: RunFinal): Promise<number> {
  const started = new Date().toISOString();
  const dbPath = flag(args, "--ledger-db") ?? flag(args, "--db") ?? DEFAULT_DB;
  const projectsDir = flag(args, "--projects-dir") ?? flag(args, "--projects") ?? DEFAULT_PROJECTS;
  const repoDir = flag(args, "--repo") ?? Deno.cwd();
  const cliCapStr = flag(args, "--cap");
  const cliCap = cliCapStr !== null ? Number(cliCapStr) : null;
  if (cliCapStr !== null && (!Number.isFinite(cliCap) || cliCap! <= 0)) {
    console.error(`invalid --cap value: ${cliCapStr}`);
    return 2;
  }
  const cliTitle = flag(args, "--title");
  const cliDesc = flag(args, "--description");
  let model: string;
  try {
    model = resolveImplementModel(flag(args, "--model"));
  } catch (err) {
    console.error((err as Error).message);
    return 2;
  }
  const dryAdmit = args.includes("--dry-admit");
  const fromHead = args.includes("--from-head");
  const requestedTargets = flags(args, "--target");
  const timeoutStr = flag(args, "--timeout-min");
  const timeoutMin = timeoutStr !== null ? Number(timeoutStr) : 45;
  if (!Number.isFinite(timeoutMin) || timeoutMin <= 0) {
    console.error(`invalid --timeout-min value: ${timeoutStr}`);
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
  // A run from the working tree's HEAD has no origin/main base to open a PR against: --from-head never publishes.
  const noPublish = args.includes("--no-publish") || fromHead;
  if (fromHead && !args.includes("--no-publish")) console.error("--from-head implies --no-publish: nothing is pushed and no PR is opened");

  // 1. Admission & host safety
  const loaded = await loadUnifiedConfig();
  if (!loaded.exists || !loaded.config) {
    console.error(`admit refused: missing ${USER_CONFIG_CUE}`);
    return 3;
  }
  const cfg = loaded.config;

  await importAll(projectsDir, dbPath, null);
  const db = open(dbPath);
  const prior = attemptsForKey(db, key);
  const limitCheck = checkAttemptLimit(prior, "implement", cfg.job);
  if (!limitCheck.allowed) {
    db.close();
    console.error(`admit refused: ${limitCheck.reason}`);
    return 3;
  }
  const today = dayOf(Date.now())!;
  const weekAgo = dayOf(Date.now() - 6 * 86400_000)!;
  const { issueSpent, weekSpent } = spendForCaps(db, key, weekAgo, today);
  db.close();

  const capDecision = effectiveCap(cfg.caps, issueSpent, weekSpent, cliCap);
  const profile = substrateCfg.vm.profile;
  // This controller runs on the Mac, so the Mac's free memory, swap and foreign Colima VMs still gate a run (the in-cluster controller of the design drops
  // them). A release's hold (/tmp/pronto-stacks) is not read: slot.ts guards the release lane. The cluster's capacity is asked below.
  const [mem, vms] = await Promise.all([
    readMacMemory(),
    listColimaVms([...Object.keys(cfg.vm), profile]),
  ]);
  const admit = checkAdmission({
    configExists: true,
    freeMemFrac: mem.freeMemFrac,
    swapGB: mem.swapGB,
    releaseHeld: false,
    foreignVms: vms.foreignRunning,
    cap: capDecision.cap,
    capReason: capDecision.reason,
    admit: cfg.admit,
  }, cfg.admit);
  if (!admit.admitted) {
    console.error(`admit refused: ${admit.reasons.join("; ")}`);
    return 3;
  }

  const repoKind = await detectRepoKind(repoDir);
  let wf: ReturnType<typeof buildProntoWorkflowCommands>;
  try {
    // Actor 2's verbs for a pronto target come from the trusted base commit (the ref the base bundle is cut from), never Actor 1's tree.
    let targetConfig: { admittedTargets?: { path: string; admitted?: boolean; fromRoot?: boolean; verbs?: string[] }[] } | undefined;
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
  const transport = await resolveKubeTransport(profile);
  const nodesRes = await runKubectl(transport, profile, ["get", "nodes", "-o", "json"]);
  if (!nodesRes.ok) {
    console.error(`admit refused: could not inspect nodes: ${nodesRes.stderr.trim()}`);
    return 3;
  }
  const nodesStatus = parseNodeStatuses(nodesRes.stdout);
  const placement = planMultiNodeActors(nodesStatus, substrateCfg.workerPools);
  if (!placement.valid || !placement.implement || !placement.verify) {
    console.error(`admit refused: ${placement.reason ?? "invalid multi-node placement"}`);
    return 3;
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
      admitted: true,
    }, null, 2));
    return 0;
  }

  const issueInfo = await loadIssueDetails(key, repoDir, cliTitle, cliDesc);
  // The controller never reads the Claude token: the meter holds it. This run has its own key (the Secret atenet-egress reads it from) and its
  // registration at the meter.
  // The meter's own Claude token cannot be read from here (it holds it; the state API does not report it), so the early refusal stays on what
  // `provision-secret` copies into the cluster: the Keychain credential must not expire within the run. (The value is not kept.)
  try {
    await readClaudeToken(tokenMarginMs(timeoutMin));
  } catch (err) {
    console.error(`admit refused: ${(err as Error).message}`);
    return 3;
  }
  const mr = newMeterRun();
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
  const closeAttempt = async (exit: number, why: string | null, fields: MoveFields = {}) => {
    if (attemptEnded) return;
    attemptEnded = true;
    await state.close(exit, why === null ? null : redactSecrets(why, [mr.runKey]).slice(0, meterRules.attempts.fields.reason), fields).catch((e) => console.error(`attempt not closed: ${(e as Error).message}`));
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
    Deno.addSignalListener("SIGINT", earlySig);
    Deno.addSignalListener("SIGTERM", earlySig);
  }

  if (!args.includes("--skip-devflow")) {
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

  const attemptN = limitCheck.nextN;
  const slugBranch = branchName(key, issueInfo.title);
  const shortId = runShortId(mr.runId);
  const actorA = `fa-${key.toLowerCase()}-${shortId}`;
  const actorB = `fb-${key.toLowerCase()}-${shortId}`;
  const createdActors = new Set<string>();
  const createdTemplates = new Set<string>();
  const activeProxies = new Set<ProxyHandle>();
  const tmpDir = Deno.makeTempDirSync({ prefix: "factory-sub-" });

  let exitCode = 6;
  let reason: string | null = null;
  let costUsd: number | null = null;
  let ledgerCostUsd: number | null = null;
  let session: string | null = null;
  // Set right before Claude is started: a run that fails earlier (a stale image, a setup error) spent nothing, and the ledger says so.
  let claudeStarted = false;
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
  const PUBLISH_BUDGET_MIN = 10;
  const samples: { atMs: number; freeMemFrac: number; swapGB: number }[] = [];
  // Until Claude starts, the setup (actor create, repo copy, the image check) has its own budget: --timeout-min is Claude's alone
  // (attempt 5 of PRONTO-946 lost ~5 of its 25 minutes to the setup before Claude ran, and the watcher's abort pre-empted the transcript).
  let deadlineMs = Date.now() + SETUP_BUDGET_MIN * 60_000;
  let deadlineMin = SETUP_BUDGET_MIN;
  // One line per phase on stderr (elapsed seconds, no secrets), so a quiet run says where it is.
  const runStarted = Date.now();
  const progress = (msg: string): void => console.error(`[run ${key}] +${Math.round((Date.now() - runStarted) / 1000)}s ${msg}`);
  const watcher = setInterval(async () => {
    // Memory is sampled before the deadline is looked at: a run already past its deadline can still be evicted (sticky), never missed.
    try {
      const m = await readMacMemory();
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
    if (!await settlePending(pending)) {
      const msg = "create still in flight at teardown";
      console.error(`LEAK: ${msg}`);
      remaining.push(msg);
    }
    for (const p of [...activeProxies]) await p.close().catch(() => {});
    for (const a of [...createdActors]) {
      const leaks = await teardownActor(transport, profile, a);
      if (leaks.length === 0) createdActors.delete(a);
      else for (const l of leaks) { console.error(`LEAK: ${l}`); remaining.push(l); }
    }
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
      try {
        const rdb = open(dbPath);
        recordAttempt(rdb, {
          key, n: attemptN, kind: "implement", started, ended: new Date().toISOString(),
          cap_usd: capDecision.cap, claude_cost_usd: costUsd, session, exit: sigExit,
          reason: redactSecrets(sigReason, [mr.runKey]), pr: prNumber, head: headSha, pushed_head: pushedHead,
          claude_started: claudeStarted ? 1 : 0,
        });
        rdb.close();
      } catch { /* best effort */ }
      try { Deno.removeSync(tmpDir, { recursive: true }); } catch { /* best effort */ }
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
    // This run's own ActorTemplates, named by its run id: created here, deleted in the teardown, never recreated or shared.
    await track(() => createRunTemplates(transport, profile, mr.runId, createdTemplates));
    progress("actor templates ready; creating Actor 1");
    // The run key's Secret and the registration come first: the actor's route reads the key from the Secret. (Marked before the create
    // inside, so a half-applied create is still deleted at teardown.)
    await track(() => startMeterRun(transport, profile, mr, { issue: key, caps: meterCaps(capDecision.cap, cfg.caps) }, meterTunnels));
    // The meter's word is the run's stop: when a cap is crossed the run's state turns `stopped` and the live phase is aborted from here, outside the sandbox.
    let pollFailures = 0;
    let polling = false;
    meterWatch = setInterval(async () => {
      if (meterStop !== null || polling) return;
      polling = true;
      try {
        // No answer is not "all well": too many in a row stop the run (a run the controller cannot see is one it cannot cap).
        const poll = meterPoll(pollFailures, await meterStatus(transport, profile, mr));
        pollFailures = poll.failures;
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
    const base = await prepareRepoBundle(repoDir, mainBundle, tmpDir, fromHead);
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

    progress("Actor 1 repo ready; checking the image's hatch-src cache");
    // Before any spend: main's hatch-src lockfile must be the one the image's npm cache was warmed with (sandbox/actor/hatch-deps.sh).
    const depsA = await hatchDepsFailure(proxyA.url, phase.signal);
    if (depsA !== null) {
      throw new Error(depsA);
    }

    const brief = buildBrief({ key, title: issueInfo.title, description: issueInfo.description }, "", wf.steps);
    const claudeCmd = `claude -p --model ${shellQuote(model)} --max-budget-usd ${capDecision.cap} --output-format json --permission-mode bypassPermissions`;
    // --timeout-min starts here. The watcher's deadline is a minute later, so the process's own timeout fires first and the run still
    // reads the transcript (a watcher abort skips it).
    deadlineMs = Date.now() + (timeoutMin + 1) * 60_000;
    deadlineMin = timeoutMin;
    progress(`claude starting (model ${model}, timeout ${timeoutMin} min)`);
    // The attempt must be `running` at the meter before Claude spends anything: a move that does not land stops the run here.
    const toRunning = await state.move("running", { claudeStarted: 1 });
    if (!toRunning.ok) throw new Error(`the attempt ledger did not take running: ${toRunning.message ?? toRunning.state}`);
    claudeStarted = true;
    const claudeProc = await actorRunProcess(proxyA.url, {
      command: claudeCmd,
      cwd: "/work/repo",
      stdin: brief,
      timeoutMs: timeoutMin * 60_000,
    }, { abortSignal: phase.signal });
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
    costUsd = parsed.costUsd;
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
    try {
      await importAll(projectsDir, dbPath, null);
      if (session) {
        const ldb = open(dbPath);
        try { ledgerCostUsd = sessionListUsd(ldb, session); } finally { ldb.close(); }
        // No figure from Claude (it timed out): the row carries the ledger's list price rather than nothing.
        if (costUsd === null) costUsd = ledgerCostUsd;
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
    const depsA2 = await hatchDepsFailure(proxyA.url, phase.signal);
    if (depsA2 !== null) {
      exitCode = 6;
      reason = depsA2;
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

    progress("Actor 2 repo ready; checking the image's hatch-src cache");
    // The image's npm cache was warmed for one hatch-src lockfile; a checkout with another fails here by name.
    const depsB = await hatchDepsFailure(proxyB.url, phase.signal);
    if (depsB !== null) {
      exitCode = 6;
      reason = depsB;
      console.error(redactSecrets(JSON.stringify({ key, exit: exitCode, reason }), [mr.runKey]));
      return exitCode;
    }

    const stepResults: { name: string; ok: boolean; code: number; stderr: string; durationMs: number }[] = [];
    for (const step of wf.steps) {
      const envPrefix = Object.entries(step.env as Record<string, string>).map(([k, v]) => `export ${k}=${shellQuote(v)}; `).join("");
      const t0 = Date.now();
      const r = await actorRunProcess(proxyB.url, {
        command: `export DENO_NO_UPDATE_CHECK=1; ${envPrefix}${step.cmd}`,
        cwd: "/work/repo",
        timeoutMs: step.timeoutMs,
      }, { abortSignal: phase.signal });
      stepResults.push({ name: step.cmd, ok: r.code === 0, code: r.code ?? 1, stderr: r.stderr, durationMs: Date.now() - t0 });
      progress(`gate step "${step.cmd.slice(0, 60)}" exit ${r.code} in ${Math.round((Date.now() - t0) / 1000)}s`);
      if (r.code !== 0) break;
    }
    // The head Actor 2 verified is the head the controller publishes: one more step, checked against the controller's own rev-parse.
    let actor2Head: string | null = null;
    if (headSha !== null && stepResults.every((s) => s.ok)) {
      const t0 = Date.now();
      const hr = await actorRunProcess(proxyB.url, { command: "git rev-parse HEAD", cwd: "/work/repo", timeoutMs: 60_000 }, { abortSignal: phase.signal });
      actor2Head = hr.code === 0 ? hr.stdout.trim() : null;
      const same = actor2Head === headSha;
      stepResults.push({ name: "git rev-parse HEAD (= verified head)", ok: same, code: same ? 0 : 1, stderr: same ? "" : `Actor 2 HEAD ${actor2Head} != verified ${headSha}`, durationMs: Date.now() - t0 });
    }
    const wfSummary = evaluateWorkflowRun(stepResults);
    progress(`gate ${wfSummary.ok ? "passed" : "failed"}; running the isolation probes`);
    const isoSummary = await runIsolationProbeSuite(proxyB.url, "verify");
    progress(`isolation probes ${isoSummary.passed ? "passed" : "failed"}`);

    if (!wfSummary.ok || !isoSummary.passed) {
      exitCode = 6;
      const failParts: string[] = [];
      if (!wfSummary.ok) failParts.push(`workflow failed: ${wfSummary.failedSteps.map((s) => `${s.name}(${s.code})`).join(", ")}`);
      if (!isoSummary.passed) failParts.push(`isolation failed: ${isoSummary.failures.map((f) => f.name).join(", ")}`);
      reason = failParts.join("; ");
      console.error(redactSecrets(JSON.stringify({
        key,
        exit: exitCode,
        reason,
        failedSteps: wfSummary.failedSteps,
        isolationFailures: isoSummary.failures,
      }), [mr.runKey]));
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
      exitCode = exitCode === 0 ? 6 : exitCode;
      reason = (err as Error).message;
    }
    ({ exit: exitCode, reason } = exitWithMeter({ exit: exitCode, reason, meterStop, aborted: stopped }));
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
        await closeAttempt(exitCode, reason, attemptFields());
        try {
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
            claude_started: claudeStarted ? 1 : 0,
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
    }
  }
}

/** Whatever the work or the probe said, a teardown that left something behind is LEAK_EXIT. */
function failOnLeaks(code: number): number {
  return leakedCount > 0 ? LEAK_EXIT : code;
}

export async function main(args: string[]): Promise<number> {
  const [verb, ...rest] = args;
  if (verb === "status") return await cmdStatus();
  if (verb === "up") return await cmdUp();
  if (verb === "provision-secret") return await cmdProvisionSecret();
  if (verb === "provision-gh-secret") return await cmdProvisionGhSecret(rest);
  if (verb === "check-token") return await cmdCheckToken(rest);
  if (verb === "verify-isolation") return failOnLeaks(await cmdVerifyIsolation());
  if (verb === "run") {
    const [key, ...runRest] = rest;
    if (!key || !/^[A-Z]+-\d+$/i.test(key)) {
      console.error("usage: pronto-factory substrate run <KEY> [--repo <path>] [--cap <usd>] [--ledger-db <path>] [--projects-dir <path>] [--title <t>] [--description <d>] [--dry-admit] [--timeout-min <n>] [--verify-timeout-min <n>] [--from-head] [--no-publish]");
      return 2;
    }
    return failOnLeaks(await cmdRun(key.toUpperCase(), runRest));
  }
  console.error("usage: pronto-factory substrate status|up|provision-secret|provision-gh-secret|check-token|verify-isolation|run <KEY> [options]");
  return 2;
}

if (import.meta.main) Deno.exit(await main(Deno.args));
