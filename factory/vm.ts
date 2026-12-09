// Colima VM lifecycle, health, isolation verification, and macOS memory reads for pronto-factory.
// Pure decisions live in factory/vm.js (tested in tests/unit/factory_vm.cue).
import { dirname, join } from "node:path";
import {
  checkMountIsolation,
  colimaConfigYaml,
  colimaStartArgs,
  config as defaultConfig,
  dockerContextName,
  hasDockerRuntime,
  parseColimaList,
  parseMacMemory,
} from "./vm.js";

const HOME = Deno.env.get("HOME") ?? "";
const CACHE_ROOT = join(Deno.env.get("XDG_CACHE_HOME") ?? join(HOME, ".cache"), "pronto", "factory");
const COLIMA_HOME = Deno.env.get("COLIMA_HOME") ?? join(HOME, ".colima");

async function runCmd(cmd: string, args: string[], opts: { env?: Record<string, string>; timeoutMs?: number } = {}) {
  const child = new Deno.Command(cmd, { args, env: opts.env, stdout: "piped", stderr: "piped" }).spawn();
  const outPromise = child.output();
  if (!opts.timeoutMs) {
    const out = await outPromise;
    const dec = new TextDecoder();
    return { ok: out.success, code: out.code, timedOut: false, stdout: dec.decode(out.stdout), stderr: dec.decode(out.stderr) };
  }
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeoutPromise = new Promise<{ timedOut: true }>((resolve) => {
    timer = setTimeout(() => {
      try { child.kill("SIGKILL"); } catch { /* already gone */ }
      // Cancel inherited pipes so grandchild processes (e.g. limactl/ssh) cannot block timeout return.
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
  return { ok: res.out.success, code: res.out.code, timedOut: false, stdout: dec.decode(res.out.stdout), stderr: dec.decode(res.out.stderr) };
}

/** Ensures the empty read-only mount directory exists (0700) and contains no files. */
export function ensureEmptyMountDir(vmCfg = defaultConfig.vm.factory, cacheRoot = CACHE_ROOT): string {
  const dir = join(cacheRoot, vmCfg.mountDir);
  Deno.mkdirSync(dir, { recursive: true, mode: 0o700 });
  for (const _ of Deno.readDirSync(dir)) {
    throw new Error(`factory empty mount directory is not empty: ${dir}`);
  }
  return dir;
}

/** Writes `$COLIMA_HOME/<profile>/colima.yaml` idempotently from `factory/config.cue`. */
export function writeColimaConfig(vmCfg = defaultConfig.vm.factory, emptyMountDir: string, colimaHome = COLIMA_HOME): string {
  const path = join(colimaHome, vmCfg.profile, "colima.yaml");
  Deno.mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  const yaml = colimaConfigYaml(vmCfg, emptyMountDir);
  Deno.writeTextFileSync(path, yaml, { mode: 0o600 });
  return path;
}

/** Reads running Colima profiles and separates factory-owned profiles from foreign VMs. */
export async function listColimaVms(ownProfiles: string[] = Object.keys(defaultConfig.vm)) {
  const r = await runCmd("colima", ["list", "--json"]);
  if (!r.ok) {
    const fallback = await runCmd("colima", ["list"]);
    if (!fallback.ok) throw new Error(`colima list failed: ${fallback.stderr.trim()}`);
    return parseColimaList(fallback.stdout, ownProfiles);
  }
  return parseColimaList(r.stdout, ownProfiles);
}

/** Reads macOS free memory fraction (`kern.memorystatus_level`) and swap used GB (`vm.swapusage`). */
export async function readMacMemory() {
  const [lvl, swp] = await Promise.all([
    runCmd("sysctl", ["-n", "kern.memorystatus_level"], { timeoutMs: 10_000 }),
    runCmd("sysctl", ["-n", "vm.swapusage"], { timeoutMs: 10_000 }),
  ]);
  if (!lvl.ok || !swp.ok) {
    return { freeMemFrac: null, swapGB: null };
  }
  return parseMacMemory(lvl.stdout, swp.stdout);
}

/** Lists running Docker containers on the factory VM context (bounded timeout so a wedged daemon never hangs). */
export async function runningContainers(context: string, timeoutMs = 15_000): Promise<string[]> {
  const r = await runCmd("docker", ["--context", context, "ps", "-q"], { timeoutMs });
  if (!r.ok) return [];
  return r.stdout.split(/\r?\n/).map((s) => s.trim()).filter(Boolean);
}

/** Checks Docker readiness and registered runtimes inside the VM (bounded timeout so a wedged daemon reads as not ready). */
export async function dockerHealth(context: string, runtimeName = "runsc", timeoutMs = 15_000) {
  const r = await runCmd("docker", ["--context", context, "info", "--format", "{{json .Runtimes}}"], { timeoutMs });
  if (!r.ok) return { ready: false, hasRuntime: false, error: r.timedOut ? "docker info timed out" : r.stderr.trim() };
  return { ready: true, hasRuntime: hasDockerRuntime(r.stdout, runtimeName), error: null };
}

/** Checks inside the Colima VM that no Mac host directory except the empty mount is visible (bounded timeout). */
export async function verifyMountIsolation(profile: string, emptyMountDir: string, timeoutMs = 15_000) {
  const r = await runCmd("colima", ["ssh", "--profile", profile, "--", "cat", "/proc/mounts"], { timeoutMs });
  if (!r.ok) throw new Error(`colima ssh /proc/mounts failed: ${r.timedOut ? "timed out" : r.stderr.trim()}`);
  return checkMountIsolation(r.stdout, emptyMountDir);
}

/** Starts the factory Colima profile if stopped, waits for Docker, and verifies mount isolation and gVisor runtime. */
export async function vmUp(vmCfg = defaultConfig.vm.factory, opts: { requireGvisor?: boolean; cacheRoot?: string } = {}) {
  const emptyMountDir = ensureEmptyMountDir(vmCfg, opts.cacheRoot ?? CACHE_ROOT);
  const vms = await listColimaVms(Object.keys(defaultConfig.vm));
  if (vms.foreignRunning.length > 0) {
    throw new Error(`foreign Colima VM running (${vms.foreignRunning.join(", ")}): refusing to start ${vmCfg.profile}`);
  }
  writeColimaConfig(vmCfg, emptyMountDir);
  const context = dockerContextName(vmCfg.profile);
  if (!vms.ownRunning.includes(vmCfg.profile)) {
    const start = await runCmd("colima", colimaStartArgs(vmCfg, emptyMountDir));
    if (!start.ok) throw new Error(`colima start ${vmCfg.profile} failed: ${start.stderr.trim() || start.stdout.trim()}`);
  }
  // Wait up to 30 s for Docker daemon readiness.
  let health = await dockerHealth(context, vmCfg.gvisorRuntime);
  for (let i = 0; !health.ready && i < 15; i++) {
    await new Promise((r) => setTimeout(r, 2000));
    health = await dockerHealth(context, vmCfg.gvisorRuntime);
  }
  if (!health.ready) throw new Error(`Docker in ${context} did not become ready: ${health.error}`);
  if (opts.requireGvisor && !health.hasRuntime) {
    throw new Error(`runtime ${vmCfg.gvisorRuntime} not registered in ${context}`);
  }
  const iso = await verifyMountIsolation(vmCfg.profile, emptyMountDir);
  if (!iso.isolated) {
    throw new Error(`VM mount isolation failed: ${iso.violations.join("; ")}`);
  }
  return { profile: vmCfg.profile, context, emptyMountDir, hasGvisor: health.hasRuntime };
}

/** Stops the factory Colima profile if no other containers are running (unless `force` is true). */
export async function vmDown(profile = defaultConfig.vm.factory.profile, opts: { force?: boolean } = {}) {
  const context = dockerContextName(profile);
  if (!opts.force) {
    const active = await runningContainers(context);
    if (active.length > 0) return { stopped: false, reason: `${active.length} container(s) still running` };
  }
  const r = await runCmd("colima", ["stop", "--profile", profile], { timeoutMs: 30_000 });
  if (!r.ok) throw new Error(`colima stop ${profile} failed: ${r.timedOut ? "timed out" : r.stderr.trim()}`);
  return { stopped: true, reason: null };
}

export async function main(args: string[]): Promise<number> {
  const [verb, ...rest] = args;
  const vmCfg = defaultConfig.vm.factory;
  if (verb === "config") {
    const emptyMountDir = ensureEmptyMountDir(vmCfg);
    console.log(colimaConfigYaml(vmCfg, emptyMountDir));
    return 0;
  }
  if (verb === "status") {
    const [vms, mem] = await Promise.all([listColimaVms(Object.keys(defaultConfig.vm)), readMacMemory()]);
    const ctx = dockerContextName(vmCfg.profile);
    const running = vms.ownRunning.includes(vmCfg.profile);
    const health = running ? await dockerHealth(ctx, vmCfg.gvisorRuntime) : { ready: false, hasRuntime: false, error: null };
    console.log(JSON.stringify({ profile: vmCfg.profile, running, context: ctx, docker: health, foreignRunning: vms.foreignRunning, memory: mem }, null, 2));
    return 0;
  }
  if (verb === "up") {
    const info = await vmUp(vmCfg, { requireGvisor: rest.includes("--require-gvisor") });
    console.log(JSON.stringify(info, null, 2));
    return 0;
  }
  if (verb === "down") {
    const res = await vmDown(vmCfg.profile, { force: rest.includes("--force") });
    console.log(JSON.stringify(res, null, 2));
    return 0;
  }
  console.error("usage: pronto-factory vm up|down|status|config [--require-gvisor] [--force]");
  return 2;
}

if (import.meta.main) Deno.exit(await main(Deno.args));
