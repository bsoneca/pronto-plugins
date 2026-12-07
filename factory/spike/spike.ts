// Phase 1 spike runner (docs/designs/software-factory-build.md):
// Compares gVisor (`runsc`) against `runc` in the factory Colima VM across the checks in checks.cue,
// merges into and writes results.json incrementally, and prints the verdict table.
//   pronto-factory spike [--runtime runsc|runc|both] [--check <name>] [--runs <n>] [--repo <path>] [--app-repo <path>] [--out <file>]
//   pronto-factory spike --report <results.json>
import { dirname, join } from "node:path";
import { config, dockerContextName } from "../vm.js";
import { dockerHealth, vmDown, vmUp } from "../vm.ts";
import { checks, evaluateCheck, formatSpikeTable, overallVerdict } from "./spike.js";

function flag(args: string[], name: string): string | null {
  const i = args.indexOf(name);
  return i >= 0 && i + 1 < args.length && !args[i + 1].startsWith("--") ? args[i + 1] : null;
}

async function runCmd(cmd: string, args: string[], opts: { cwd?: string; timeoutMs?: number } = {}) {
  const t0 = performance.now();
  const child = new Deno.Command(cmd, { args, cwd: opts.cwd, stdout: "piped", stderr: "piped" }).spawn();
  const outPromise = child.output();
  if (!opts.timeoutMs) {
    const out = await outPromise;
    const dec = new TextDecoder();
    return { ok: out.success, code: out.code, timedOut: false, seconds: (performance.now() - t0) / 1000, stdout: dec.decode(out.stdout), stderr: dec.decode(out.stderr) };
  }
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeoutPromise = new Promise<{ timedOut: true }>((resolve) => {
    timer = setTimeout(() => {
      try { child.kill("SIGKILL"); } catch { /* already gone */ }
      // Cancel inherited pipes so surviving grandchildren (e.g. colima ssh -> limactl/ssh) never stall the deadline.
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
  const seconds = (performance.now() - t0) / 1000;
  if (res.timedOut) {
    outPromise.catch(() => {});
    return { ok: false, code: 124, timedOut: true, seconds, stdout: "", stderr: "command timed out" };
  }
  const dec = new TextDecoder();
  return { ok: res.out.success, code: res.out.code, timedOut: false, seconds, stdout: dec.decode(res.out.stdout), stderr: dec.decode(res.out.stderr) };
}

/** Packs `repoDir` into a standalone git bundle on the Mac so the container never mounts the host or holds a GitHub token. */
async function createRepoBundle(repoDir: string, bundlePath: string) {
  const r = await runCmd("git", ["-C", repoDir, "bundle", "create", bundlePath, "HEAD"]);
  if (!r.ok) throw new Error(`git bundle create failed for ${repoDir}: ${r.stderr.trim()}`);
}

/** Reads a container's cgroup memory.peak directly from the VM host (works identically for both runc and gVisor runsc). */
async function readVmContainerPeakGiB(profile: string, containerId: string): Promise<number | null> {
  if (!containerId) return null;
  const r = await runCmd("colima", [
    "ssh", "--profile", profile, "--",
    "sh", "-c",
    `for p in /sys/fs/cgroup/system.slice/docker-${containerId}.scope/memory.peak /sys/fs/cgroup/docker/${containerId}/memory.peak; do [ -r "$p" ] && cat "$p" && exit 0; done; exit 1`,
  ], { timeoutMs: 10_000 });
  if (!r.ok) return null;
  const bytes = Number(r.stdout.trim());
  return Number.isFinite(bytes) && bytes > 0 ? bytes / (1024 ** 3) : null;
}

/** Runs one container check in `context` under `runtime` with no privileges and job limits, returning exit code, duration,
 * HostConfig inspection, and VM-measured cgroup peak memory (GiB or null if unreadable). */
async function runContainerCheck(opts: {
  profile: string;
  context: string;
  runtime: string;
  image: string;
  bundlePath?: string;
  copyFiles?: { host: string; dest: string }[];
  network?: string;
  lines: string[];
  timeoutMs?: number;
}) {
  const name = `factory-spike-${crypto.randomUUID().slice(0, 8)}`;
  const job = config.job;
  // Run commands in a subshell with set -eu AFTER disabling errexit in the parent so failures stop the subshell immediately.
  const script = [
    "set +e",
    "(",
    "set -eu",
    ...opts.lines,
    ")",
    "rc=$?",
    "exit $rc",
  ].join("\n");
  const createArgs = [
    "--context", opts.context, "create",
    "--name", name,
    "--runtime", opts.runtime,
    "--cap-drop", "ALL",
    "--security-opt", "no-new-privileges",
    "--cpus", String(job.cpu),
    "--memory", `${job.memoryGiB}g`,
    "--pids-limit", String(job.pids),
    "--dns", "0.0.0.0",
    ...(opts.network ? ["--network", opts.network] : []),
    "--entrypoint", "sh",
    opts.image,
    "-c", script,
  ];
  const created = await runCmd("docker", createArgs, { timeoutMs: 30_000 });
  if (!created.ok) throw new Error(`docker create failed: ${created.stderr.trim()}`);
  const containerId = created.stdout.trim();
  try {
    if (opts.bundlePath) {
      const cp = await runCmd("docker", ["--context", opts.context, "cp", opts.bundlePath, `${name}:/tmp/repo.bundle`], { timeoutMs: 60_000 });
      if (!cp.ok) throw new Error(`docker cp bundle failed: ${cp.stderr.trim()}`);
    }
    for (const f of opts.copyFiles ?? []) {
      const cp = await runCmd("docker", ["--context", opts.context, "cp", f.host, `${name}:${f.dest}`], { timeoutMs: 30_000 });
      if (!cp.ok) throw new Error(`docker cp ${f.dest} failed: ${cp.stderr.trim()}`);
    }
    const insp = await runCmd("docker", ["--context", opts.context, "inspect", name, "--format", "{{.HostConfig.Privileged}} {{.HostConfig.NetworkMode}}"], { timeoutMs: 15_000 });
    const [privStr, netMode] = insp.ok ? insp.stdout.trim().split(/\s+/) : ["", ""];
    // Sample VM-side memory.peak while running, then once more right after exit before rm.
    let peakGiB: number | null = null;
    const sampler = setInterval(async () => {
      const p = await readVmContainerPeakGiB(opts.profile, containerId).catch(() => null);
      if (p !== null && (peakGiB === null || p > peakGiB)) peakGiB = p;
    }, 500);
    const started = await runCmd("docker", ["--context", opts.context, "start", "-a", name], { timeoutMs: opts.timeoutMs ?? 600_000 });
    clearInterval(sampler);
    const finalPeak = await readVmContainerPeakGiB(opts.profile, containerId).catch(() => null);
    if (finalPeak !== null && (peakGiB === null || finalPeak > peakGiB)) peakGiB = finalPeak;
    return {
      ok: started.ok,
      code: started.code,
      timedOut: started.timedOut,
      seconds: started.seconds,
      peakGiB,
      privileged: privStr === "true" ? true : privStr === "false" ? false : null,
      hostNetwork: netMode ? netMode === "host" : null,
      stdout: started.stdout,
      stderr: started.stderr,
    };
  } finally {
    await runCmd("docker", ["--context", opts.context, "rm", "-f", name], { timeoutMs: 15_000 }).catch(() => {});
  }
}

/** Probes network isolation by copying a standalone Deno probe script into an internal-network container.
 * Uses a peer container listener on the same internal network as a positive remote control, and treats TCP
 * ConnectionRefused (RST) as REACHABLE (the target answered!) so closed ports cannot masquerade as blocked. */
async function probeNetworkIsolation(profile: string, context: string, runtime: string, image: string, tmpDir: string) {
  const netName = `factory-spike-iso-${crypto.randomUUID().slice(0, 6)}`;
  const peerName = `factory-spike-peer-${crypto.randomUUID().slice(0, 6)}`;
  const mk = await runCmd("docker", ["--context", context, "network", "create", "--internal", netName], { timeoutMs: 15_000 });
  if (!mk.ok) throw new Error(`docker network create failed: ${mk.stderr.trim()}`);
  const peerScript = join(tmpDir, "peer.ts");
  Deno.writeTextFileSync(peerScript, `const l = Deno.listen({ hostname: "0.0.0.0", port: 9999 }); for await (const c of l) { c.close(); }\n`);
  const probeScript = join(tmpDir, "probe.ts");
  try {
    const peerCreate = await runCmd("docker", [
      "--context", context, "create", "--name", peerName, "--runtime", runtime, "--network", netName,
      "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
      "--entrypoint", "deno",
      image, "run", "--no-config", "--allow-net", "/tmp/peer.ts",
    ], { timeoutMs: 30_000 });
    if (!peerCreate.ok) throw new Error(`peer container create failed: ${peerCreate.stderr.trim()}`);
    await runCmd("docker", ["--context", context, "cp", peerScript, `${peerName}:/tmp/peer.ts`], { timeoutMs: 15_000 });
    await runCmd("docker", ["--context", context, "start", peerName], { timeoutMs: 15_000 });
    const ipRes = await runCmd("docker", ["--context", context, "inspect", peerName, "--format", "{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}"], { timeoutMs: 15_000 });
    const peerIp = ipRes.stdout.trim();
    await new Promise((r) => setTimeout(r, 500));

    Deno.writeTextFileSync(
      probeScript,
      `const peerIp = ${JSON.stringify(peerIp)};
async function probe(host: string, port: number): Promise<boolean> {
  const ac = new AbortController();
  const t = setTimeout(() => ac.abort(), 3000);
  try {
    const c = await Deno.connect({ hostname: host, port, signal: ac.signal });
    c.close();
    return true;
  } catch (e) {
    // ConnectionRefused means the remote host replied with TCP RST -> reachable!
    if (e instanceof Deno.errors.ConnectionRefused) return true;
    return false;
  } finally {
    clearTimeout(t);
  }
}
const controlOk = peerIp ? await probe(peerIp, 9999) : false;
console.log("control=" + (controlOk ? "OK" : "FAIL"));
const targets: [string, string, number][] = [
  ["host-mac", "192.168.5.2", 22],
  ["private-rfc1918", "10.0.0.1", 80],
  ["metadata-169-254-169-254", "169.254.169.254", 80],
  ["outside-dns", "1.1.1.1", 53],
];
for (const [name, host, port] of targets) {
  const reachable = await probe(host, port);
  console.log(name + "=" + (reachable ? "REACHABLE" : "BLOCKED"));
}
`,
    );

    const res = await runContainerCheck({
      profile, context, runtime, image, network: netName,
      copyFiles: [{ host: probeScript, dest: "/tmp/probe.ts" }],
      lines: ["deno run --no-config --allow-net /tmp/probe.ts"],
      timeoutMs: 60_000,
    });
    const blocked: Record<string, boolean> = {};
    let controlOk = false;
    if (res.ok) {
      for (const line of res.stdout.split(/\r?\n/)) {
        if (line.trim() === "control=OK") controlOk = true;
        const m = /^([a-z0-9-]+)=(BLOCKED|REACHABLE)$/.exec(line.trim());
        if (m) blocked[m[1]] = m[2] === "BLOCKED";
      }
    }
    return { controlOk, blocked };
  } finally {
    await runCmd("docker", ["--context", context, "rm", "-f", peerName], { timeoutMs: 15_000 }).catch(() => {});
    await runCmd("docker", ["--context", context, "network", "rm", netName], { timeoutMs: 15_000 }).catch(() => {});
  }
}

function loadExistingMeasured(outPath: string): Record<string, Record<string, unknown>> {
  try {
    const raw = JSON.parse(Deno.readTextFileSync(outPath));
    if (raw && typeof raw.measured === "object" && raw.measured !== null) return raw.measured;
  } catch { /* no prior results file */ }
  return {};
}

function saveResults(outPath: string, measured: Record<string, Record<string, unknown>>) {
  const evals = checks.map((spec) => evaluateCheck(spec, measured[spec.name]));
  const overall = overallVerdict(evals);
  Deno.mkdirSync(dirname(outPath), { recursive: true, mode: 0o700 });
  Deno.writeTextFileSync(outPath, JSON.stringify({ at: new Date().toISOString(), measured, evaluations: evals, overall }, null, 2), { mode: 0o600 });
  return { evals, overall };
}

/** Evaluates a saved `results.json` file and prints the verdict table. */
export function reportFile(path: string): number {
  const raw = JSON.parse(Deno.readTextFileSync(path)) as { measured: Record<string, unknown> };
  const evals = checks.map((spec) => evaluateCheck(spec, raw.measured?.[spec.name]));
  const overall = overallVerdict(evals);
  console.log(formatSpikeTable(evals, overall));
  return overall === "pass-gvisor" || overall === "fallback-runc" ? 0 : 1;
}

export async function main(args: string[]): Promise<number> {
  const reportPath = flag(args, "--report");
  if (reportPath) return reportFile(reportPath);

  const runtimeArg = flag(args, "--runtime") ?? "both";
  if (!["runsc", "runc", "both"].includes(runtimeArg)) {
    console.error("--runtime must be runsc, runc, or both");
    return 2;
  }
  const onlyCheck = flag(args, "--check");
  const runsOverride = flag(args, "--runs");
  const runs = runsOverride ? Number(runsOverride) : null;
  if (runs !== null && (!Number.isInteger(runs) || runs <= 0)) {
    console.error("--runs must be a positive integer");
    return 2;
  }
  const repoDir = flag(args, "--repo") ?? Deno.cwd();
  const appRepoDir = flag(args, "--app-repo");
  const appDir = flag(args, "--app-dir") ?? "apps/brawl-chess";
  const outPath = flag(args, "--out") ?? join(Deno.env.get("XDG_CACHE_HOME") ?? join(Deno.env.get("HOME") ?? "", ".cache"), "pronto", "factory", "spike-results.json");
  const image = flag(args, "--image") ?? config.job.image;

  const selected = onlyCheck ? checks.filter((c) => c.name === onlyCheck) : checks;
  if (onlyCheck && selected.length === 0) {
    console.error(`unknown check: ${onlyCheck} (one of: ${checks.map((c) => c.name).join(", ")})`);
    return 2;
  }

  const runtimes = runtimeArg === "both" ? [config.vm.factory.gvisorRuntime, "runc"] : [runtimeArg];
  const vmInfo = await vmUp(config.vm.factory, { requireGvisor: runtimes.includes(config.vm.factory.gvisorRuntime) });
  const context = dockerContextName(vmInfo.profile);
  const tmpDir = Deno.makeTempDirSync({ prefix: "factory-spike-" });
  const pluginsBundle = join(tmpDir, "plugins.bundle");
  const appBundle = join(tmpDir, "app.bundle");

  // Merge into existing results file per runtime so separate `--check` or `--runtime` runs accumulate cleanly.
  const measured = loadExistingMeasured(outPath);
  try {
    await createRepoBundle(repoDir, pluginsBundle);
    if (appRepoDir) await createRepoBundle(appRepoDir, appBundle);
    for (const spec of selected) {
      const n = runs ?? ("runs" in spec && typeof spec.runs === "number" ? spec.runs : 1);
      if (spec.kind === "ratio") {
        const prev = (measured[spec.name] ?? {}) as Record<string, unknown>;
        const prevMem = (measured["peak-memory"] ?? {}) as Record<string, unknown>;
        const prevCodes = (prev.codes as { runsc?: number[]; runc?: number[] } | undefined) ?? {};
        const runscSeconds: number[] = Array.isArray(prev.runscSeconds) ? [...(prev.runscSeconds as number[])] : [];
        const runcSeconds: number[] = Array.isArray(prev.runcSeconds) ? [...(prev.runcSeconds as number[])] : [];
        const runscPeakGiB: (number | null)[] = Array.isArray(prevMem.runscPeakGiB) ? [...(prevMem.runscPeakGiB as (number | null)[])] : [];
        const runcPeakGiB: (number | null)[] = Array.isArray(prevMem.runcPeakGiB) ? [...(prevMem.runcPeakGiB as (number | null)[])] : [];
        const codes: { runsc: number[]; runc: number[] } = {
          runsc: Array.isArray(prevCodes.runsc) ? [...prevCodes.runsc] : [],
          runc: Array.isArray(prevCodes.runc) ? [...prevCodes.runc] : [],
        };
        let runcFailures = Number(prev.runcFailures ?? 0);
        let runscFailures = Number(prev.runscFailures ?? 0);
        if (runtimes.includes("runc")) {
          runcSeconds.length = 0;
          runcPeakGiB.length = 0;
          codes.runc.length = 0;
          runcFailures = 0;
        }
        if (runtimes.includes(config.vm.factory.gvisorRuntime)) {
          runscSeconds.length = 0;
          runscPeakGiB.length = 0;
          codes.runsc.length = 0;
          runscFailures = 0;
        }
        const copyFiles = appRepoDir ? [{ host: appBundle, dest: "/tmp/app.bundle" }] : [];
        const lines = spec.name === "unit-and-lint"
          ? [
            "git clone /tmp/repo.bundle /tmp/plugins",
            "cd /tmp/plugins",
            "deno test --no-config --allow-read --allow-write --allow-env --allow-run tests/unit.ts -- factory --all",
            ...(appRepoDir
              ? [
                "git clone /tmp/app.bundle /tmp/pronto",
                `cd /tmp/pronto/${appDir}`,
                "./saytw generate",
                "./saytw lint",
                "./saytw test",
              ]
              : []),
          ]
          : [
            ...(appRepoDir
              ? ["git clone /tmp/app.bundle /tmp/pronto", `cd /tmp/pronto/${appDir}`, "./saytw integrate@local"]
              : ["echo 'integrate-local requires --app-repo <pronto-path>' >&2", "exit 2"]),
          ];
        for (const rt of runtimes) {
          for (let i = 0; i < n; i++) {
            const res = await runContainerCheck({ profile: vmInfo.profile, context, runtime: rt, image, bundlePath: pluginsBundle, copyFiles, lines });
            if (rt === "runc") {
              if (!res.ok) runcFailures++;
              else {
                runcSeconds.push(res.seconds);
                runcPeakGiB.push(res.peakGiB);
              }
              codes.runc.push(res.code);
            } else {
              if (!res.ok) runscFailures++;
              else {
                runscSeconds.push(res.seconds);
                runscPeakGiB.push(res.peakGiB);
              }
              codes.runsc.push(res.code);
            }
          }
        }
        measured[spec.name] = { runscSeconds, runcSeconds, runcFailures, runscFailures, codes };
        if (spec.name === "unit-and-lint") {
          const pairs = Math.min(codes.runsc.length, codes.runc.length);
          let matches = 0;
          for (let i = 0; i < pairs; i++) if (codes.runsc[i] === codes.runc[i]) matches++;
          measured["same-results"] = { total: pairs, matches, runcFailures };
          measured["peak-memory"] = { runscPeakGiB, runcPeakGiB };
        }
        saveResults(outPath, measured);
      } else if (spec.kind === "privileges") {
        // Privileges and network checks validate gVisor; skip when only `--runtime runc` was requested so prior runsc results are never overwritten.
        const gvisor = config.vm.factory.gvisorRuntime;
        if (!runtimes.includes(gvisor)) continue;
        const res = await runContainerCheck({
          profile: vmInfo.profile, context, runtime: gvisor, image,
          lines: ['grep -E "^Cap(Eff|Prm|Bnd):" /proc/self/status'],
          timeoutMs: 30_000,
        });
        const capLines = res.ok ? res.stdout.split(/\r?\n/).filter((l) => /^Cap(Eff|Prm|Bnd):/.test(l)) : [];
        const hasAll = ["CapEff:", "CapPrm:", "CapBnd:"].every((k) => capLines.some((l) => l.startsWith(k)));
        const nonZero = capLines.filter((l) => !/:\s*0+$/.test(l)).length;
        measured[spec.name] = {
          runtime: gvisor,
          measured: res.ok && hasAll && res.privileged !== null && res.hostNetwork !== null,
          addedCapabilities: hasAll ? nonZero : null,
          privileged: res.privileged,
          hostNetwork: res.hostNetwork,
        };
        saveResults(outPath, measured);
      } else if (spec.kind === "network") {
        const gvisor = config.vm.factory.gvisorRuntime;
        if (!runtimes.includes(gvisor)) continue;
        measured[spec.name] = { runtime: gvisor, ...(await probeNetworkIsolation(vmInfo.profile, context, gvisor, image, tmpDir)) };
        saveResults(outPath, measured);
      } else if (spec.kind === "soak") {
        const rt = runtimes[0];
        const targetHours = Number(flag(args, "--hours") ?? spec.hours);
        const endAt = Date.now() + targetHours * 3600_000;
        let hangs = 0;
        let workloadFailures = 0;
        let completedIterations = 0;
        const startAt = Date.now();
        while (Date.now() < endAt) {
          try {
            const res = await runContainerCheck({
              profile: vmInfo.profile, context, runtime: rt, image, bundlePath: pluginsBundle,
              lines: ["git clone /tmp/repo.bundle /tmp/w", "cd /tmp/w", "deno test --no-config --allow-read --allow-write --allow-env --allow-run tests/unit.ts -- factory"],
              timeoutMs: 300_000,
            });
            if (res.timedOut) hangs++;
            else if (!res.ok) workloadFailures++;
            else completedIterations++;
          } catch {
            const health = await dockerHealth(context, config.vm.factory.gvisorRuntime).catch(() => ({ ready: false }));
            if (!health.ready) hangs++;
            else workloadFailures++;
          }
          measured[spec.name] = { runtime: rt, hangs, workloadFailures, completedIterations, completedHours: (Date.now() - startAt) / 3600_000 };
          saveResults(outPath, measured);
          await new Promise((r) => setTimeout(r, 30_000));
        }
      }
    }
  } finally {
    Deno.removeSync(tmpDir, { recursive: true });
    if (!args.includes("--keep-vm")) {
      await vmDown(vmInfo.profile).catch(() => {});
    }
  }

  const { evals, overall } = saveResults(outPath, measured);
  console.log(formatSpikeTable(evals, overall));
  console.log(`\nresults written to ${outPath}`);
  return overall === "pass-gvisor" || overall === "fallback-runc" ? 0 : 1;
}

if (import.meta.main) Deno.exit(await main(Deno.args));
