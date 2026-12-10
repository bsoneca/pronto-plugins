// Phase 2 v1 runner: `pronto-factory run <KEY>` and `pronto-factory fix <KEY>` (docs/designs/software-factory-build.md).
// Pure decisions live in factory/run.js (tested in tests/unit/factory_run.cue).
import { dirname, join, relative } from "node:path";
import { boardOf, devflowOf } from "../devflow/spec.ts";
import { dayOf } from "./ledger.js";
import { attemptsForKey, importAll, open, recordAttempt, spendForCaps } from "./ledger.ts";
import {
  branchName,
  buildBrief,
  checkAdmission,
  checkAttemptLimit,
  checkPublish,
  effectiveCap,
  gitleaksConfigWithFactoryRules,
  hasReleaseHold,
  lastPushedHead,
  needsSecurityReview,
  parseClaudeResult,
  parseNulPaths,
  parseReviewVerdict,
  redactSecrets,
  sanitizeReviewBody,
  shouldEvict,
  textContainsSecret,
  validateTranscriptEntry,
} from "./run.js";
import { credentialArgs, gitEnvFrom, publishEnvExtras } from "./publish.js";
import { checkTokenCapabilities, readScopedToken } from "./ghtoken.ts";
import { childEnvFrom } from "./substrate.js";
import { dockerContextName } from "./vm.js";
import { listColimaVms, readMacMemory, vmDown, vmUp } from "./vm.ts";

const HOME = Deno.env.get("HOME") ?? "";
const CACHE_ROOT = join(Deno.env.get("XDG_CACHE_HOME") ?? join(HOME, ".cache"), "pronto", "factory");
const DEFAULT_DB = join(CACHE_ROOT, "ledger.sqlite");
const DEFAULT_PROJECTS = join(HOME, ".claude", "projects");
const USER_CONFIG_CUE = Deno.env.get("PRONTO_FACTORY_CONFIG") ?? join(HOME, ".config", "pronto", "factory.cue");
const REPO_ROOT = decodeURIComponent(new URL("../", import.meta.url).pathname).replace(/\/+$/, "");

function flag(args: string[], name: string): string | null {
  const i = args.indexOf(name);
  return i >= 0 && i + 1 < args.length && !args[i + 1].startsWith("--") ? args[i + 1] : null;
}

async function runCmd(cmd: string, args: string[], opts: { cwd?: string; env?: Record<string, string>; clearEnv?: boolean; stdinText?: string } = {}) {
  const p = new Deno.Command(cmd, {
    args,
    cwd: opts.cwd,
    env: opts.env,
    clearEnv: opts.clearEnv,
    stdin: opts.stdinText !== undefined ? "piped" : "null",
    stdout: "piped",
    stderr: "piped",
  }).spawn();
  if (opts.stdinText !== undefined) {
    const w = p.stdin.getWriter();
    await w.write(new TextEncoder().encode(opts.stdinText));
    await w.close();
  }
  const out = await p.output();
  const dec = new TextDecoder();
  return { ok: out.success, code: out.code, stdout: dec.decode(out.stdout), stderr: dec.decode(out.stderr) };
}

/** Unifies public `factory/config.cue` with `~/.config/pronto/factory.cue`. Returns `{ exists: false }` when the owner's config is missing. */
async function loadUnifiedConfig() {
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

/** Returns whether `pid` currently refers to a live process (using `kill -0`, matching `machine/slot.ts`). */
async function processAlive(pid: number): Promise<boolean> {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  const r = await runCmd("kill", ["-0", String(pid)], { env: { ...Deno.env.toObject(), LC_ALL: "C" } });
  return r.ok || /not permitted/i.test(r.stderr);
}

/** Checks whether a live release holds or waits in the machine's `slot.ts` pool (`queue`, `cue-queue`, `slot-<n>/weight`, `job-<pid>/weight`).
 * Reads tickets before holders (matching `slot.ts` so a release moving from queue to holder cannot slip between checks) and ignores dead PIDs. */
export async function isReleaseHeld(poolDir = Deno.env.get("STACK_POOL") ?? "/tmp/pronto-stacks"): Promise<boolean> {
  const records: string[] = [];
  for (const q of ["queue", "cue-queue"]) {
    const qDir = join(poolDir, q);
    try {
      for (const e of Deno.readDirSync(qDir)) {
        if (!e.isFile) continue;
        const m = /^([0-9]+)-([0-9]+)(?:-w)?$/.exec(e.name);
        if (!m) continue;
        const pid = Number(m[2]);
        if (!await processAlive(pid)) continue;
        try { records.push(Deno.readTextFileSync(join(qDir, e.name))); } catch { /* raced away */ }
      }
    } catch { /* queue dir absent */ }
  }
  try {
    for (const e of Deno.readDirSync(poolDir)) {
      if (!e.isDirectory || !/^(slot|job)-[0-9]+$/.test(e.name)) continue;
      let text = "";
      try { text = Deno.readTextFileSync(join(poolDir, e.name, "weight")); } catch { continue; }
      const pid = Number(text.trim().split(/\s+/)[0]);
      if (!await processAlive(pid)) continue;
      records.push(text);
    }
  } catch { /* pool directory absent */ }
  return hasReleaseHold(records);
}

/** Loads issue title and description via CLI flags or the repository's Plane/GitHub board (`devflow/spec.ts` `board.issue(key)`). */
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

/** Reads a secret from macOS Keychain via `security find-generic-password -w` into memory (never argv or disk). */
async function keychainSecret(service: string): Promise<string> {
  const r = await runCmd("security", ["find-generic-password", "-s", service, "-w"]);
  if (!r.ok) throw new Error(`Keychain item '${service}' not found: ${r.stderr.trim()}`);
  return r.stdout.trim();
}

/** Reads Claude OAuth token from Keychain (or env override) without exposing it on argv. */
async function readClaudeToken(): Promise<string> {
  const fromEnv = Deno.env.get("CLAUDE_CODE_OAUTH_TOKEN");
  if (fromEnv) return fromEnv;
  const service = Deno.env.get("PRONTO_FACTORY_CLAUDE_KEYCHAIN") ?? "pronto-factory-claude-token";
  return await keychainSecret(service);
}

/** Copies verified regular `*.jsonl` transcripts from a container or volume path into `~/.claude/projects/<destName>/`. */
async function copyVerifiedTranscriptsFromContainer(context: string, container: string, srcPath: string, destName: string, projectsDir = DEFAULT_PROJECTS, sinceMs = 0) {
  const tmpDir = Deno.makeTempDirSync({ prefix: "factory-transcripts-" });
  try {
    const cp = await runCmd("docker", ["--context", context, "cp", `${container}:${srcPath}/.`, tmpDir]);
    if (!cp.ok) return 0;
    const destRoot = join(projectsDir, destName);
    Deno.mkdirSync(destRoot, { recursive: true, mode: 0o700 });
    let copied = 0;
    const walkCopy = (dir: string) => {
      for (const e of Deno.readDirSync(dir)) {
        const full = join(dir, e.name);
        const lstat = Deno.lstatSync(full);
        const rel = relative(tmpDir, full);
        if (lstat.isSymlink) continue;
        if (lstat.isDirectory) {
          walkCopy(full);
          continue;
        }
        // The job volume keeps earlier attempts' sessions: copy only files written since this attempt began.
        if ((lstat.mtime?.getTime() ?? Infinity) < sinceMs) continue;
        const v = validateTranscriptEntry(rel, { isFile: lstat.isFile, isSymlink: lstat.isSymlink });
        if (!v.ok) continue;
        const target = join(destRoot, rel);
        Deno.mkdirSync(dirname(target), { recursive: true, mode: 0o700 });
        Deno.copyFileSync(full, target);
        Deno.chmodSync(target, 0o600);
        copied++;
      }
    };
    walkCopy(tmpDir);
    return copied;
  } finally {
    Deno.removeSync(tmpDir, { recursive: true });
  }
}

/** Copies verified regular `*.jsonl` transcripts from a Docker volume path into `~/.claude/projects/<destName>/` (only files modified at or after `sinceMs`).
 * Reading from a volume (not rootfs `/tmp`) works under gVisor's default `--overlay2=root:self`. */
async function extractTranscriptsFromVolume(context: string, volume: string, subPath: string, destName: string, projectsDir = DEFAULT_PROJECTS, sinceMs = 0) {
  const helper = `factory-tx-${crypto.randomUUID().slice(0, 8)}`;
  try {
    const cr = await runCmd("docker", ["--context", context, "create", "--name", helper, "-v", `${volume}:/work:ro`, "alpine:3.21", "true"]);
    if (!cr.ok) return 0;
    return await copyVerifiedTranscriptsFromContainer(context, helper, `/work/${subPath}`, destName, projectsDir, sinceMs);
  } finally {
    await runCmd("docker", ["--context", context, "rm", "-f", helper]);
  }
}

/** Reads OOMKilled from `docker inspect` and cgroup compute metrics written to the job volume (`/work/.factory-compute.txt`) before exit. */
async function readContainerCompute(context: string, container: string, volume: string, elapsedSec: number) {
  const stats = await runCmd("docker", ["--context", context, "inspect", container, "--format", "{{.State.OOMKilled}}"]);
  const oom = stats.ok && stats.stdout.trim() === "true";
  const tmpDir = Deno.makeTempDirSync({ prefix: "factory-comp-" });
  const helper = `factory-comp-${crypto.randomUUID().slice(0, 8)}`;
  let cpuSec: number | null = null;
  let gibSec: number | null = null;
  try {
    const cr = await runCmd("docker", ["--context", context, "create", "--name", helper, "-v", `${volume}:/work:ro`, "alpine:3.21", "true"]);
    if (cr.ok) {
      const dest = join(tmpDir, "c.txt");
      const cp = await runCmd("docker", ["--context", context, "cp", `${helper}:/work/.factory-compute.txt`, dest]);
      if (cp.ok) {
        const st = Deno.lstatSync(dest);
        // Never follow a container-created symlink or read an unbounded file on the host.
        if (st.isFile && !st.isSymlink && st.size <= 65_536) {
          const txt = Deno.readTextFileSync(dest);
          const mCpu = /usage_usec\s+(\d+)/.exec(txt);
          if (mCpu) cpuSec = Number(mCpu[1]) / 1e6;
          const mPeak = /memory_peak=(\d+)/.exec(txt);
          if (mPeak) {
            const peakBytes = Number(mPeak[1]);
            if (Number.isFinite(peakBytes) && peakBytes > 0) gibSec = (peakBytes / (1024 ** 3)) * elapsedSec;
          }
        }
      }
    }
  } finally {
    await runCmd("docker", ["--context", context, "rm", "-f", helper]);
    Deno.removeSync(tmpDir, { recursive: true });
  }
  return { oom, cpuSec, gibSec };
}

/** Fetches authoritative `refs/heads/main` from `repoDir`'s `origin` remote into an isolated bare repo inside `tmpDir`
 * and creates `outBundle` from that exact `main` commit (never the caller's feature-branch HEAD or a stale local `main`). */
export async function prepareBaseBundle(repoDir: string, outBundle: string, tmpDir: string): Promise<{ baseSha: string; seedDir: string }> {
  const urlRes = await runCmd("git", ["-C", repoDir, "remote", "get-url", "origin"]);
  if (!urlRes.ok || !urlRes.stdout.trim()) {
    throw new Error(`could not read origin URL from ${repoDir}: ${urlRes.stderr.trim()}`);
  }
  const originUrl = urlRes.stdout.trim();
  const seedDir = join(tmpDir, "seed.git");
  const init = await runCmd("git", ["init", "--bare", seedDir]);
  if (!init.ok) throw new Error(`git init --bare failed: ${init.stderr.trim()}`);
  // Opportunistically pre-populate local objects to keep the origin fetch small.
  await runCmd("git", ["-C", seedDir, "-c", "core.hooksPath=/dev/null", "fetch", "--no-tags", repoDir, "refs/remotes/origin/main:refs/heads/main"]).catch(() => {});
  const fetchOrigin = await runCmd("git", ["-C", seedDir, "-c", "core.hooksPath=/dev/null", "fetch", "--no-tags", originUrl, "+refs/heads/main:refs/heads/main"]);
  if (!fetchOrigin.ok) throw new Error(`git fetch origin main failed: ${fetchOrigin.stderr.trim()}`);
  const shaRes = await runCmd("git", ["-C", seedDir, "rev-parse", "refs/heads/main"]);
  const baseSha = shaRes.stdout.trim();
  if (!/^[0-9a-f]{40}$/i.test(baseSha)) throw new Error(`unexpected main SHA: ${baseSha}`);
  const sym = await runCmd("git", ["-C", seedDir, "symbolic-ref", "HEAD", "refs/heads/main"]);
  if (!sym.ok) throw new Error(`git symbolic-ref HEAD failed: ${sym.stderr.trim()}`);
  const mk = await runCmd("git", ["-C", seedDir, "bundle", "create", outBundle, "HEAD", "refs/heads/main"]);
  if (!mk.ok) throw new Error(`git bundle create failed: ${mk.stderr.trim()}`);
  return { baseSha, seedDir };
}

/** Runs step 5 (Publish): pulls bundle from volume, fetches with hooks off against the authoritative fetched `main` (`baseSha`),
 * checks `.github/` on NUL-delimited unquoted paths, runs gitleaks (including the Claude OAuth token rule) plus literal token scan
 * across every outgoing commit, pushes via GIT_ASKPASS, and opens/updates the PR. */
async function publishWork(opts: {
  context: string;
  runtime: string;
  volume: string;
  key: string;
  branch: string;
  title: string;
  ghRepo: string;
  seedDir: string;
  baseSha: string;
  lastHead: string | null;
  claudeToken: string;
}) {
  const tmpDir = Deno.makeTempDirSync({ prefix: "factory-pub-" });
  const helper = `factory-pub-${crypto.randomUUID().slice(0, 8)}`;
  const bundlePath = join(tmpDir, "out.bundle");
  const cloneDir = join(tmpDir, "clone");
  try {
    const pack = await runCmd("docker", [
      "--context", opts.context, "run", "--name", helper,
      "--runtime", opts.runtime,
      "--network", "none",
      "--user", "1000:1000",
      "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
      "-v", `${opts.volume}:/work`,
      "alpine/git:2.47.2",
      "-c", "safe.directory=/work/repo",
      "-C", "/work/repo", "bundle", "create", "/work/out.bundle", opts.branch,
    ]);
    if (!pack.ok) return { ok: false, exit: 8, reason: `bundle export failed: ${pack.stderr.trim()}`, pr: null, head: null, pushedHead: null, changedFiles: [] as string[], diffText: "" };
    const cp = await runCmd("docker", ["--context", opts.context, "cp", `${helper}:/work/out.bundle`, bundlePath]);
    if (!cp.ok) return { ok: false, exit: 8, reason: `docker cp bundle failed: ${cp.stderr.trim()}`, pr: null, head: null, pushedHead: null, changedFiles: [] as string[], diffText: "" };
    const bStat = Deno.lstatSync(bundlePath);
    if (!bStat.isFile || bStat.isSymlink || bStat.size > 100 * 1024 * 1024) {
      return { ok: false, exit: 8, reason: "refused non-regular or oversized bundle from container", pr: null, head: null, pushedHead: null, changedFiles: [] as string[], diffText: "" };
    }

    // Clone with --no-checkout from the fetched `seedDir` (never a stale local checkout) so no untrusted branch file ever lands in the working tree.
    const cl = await runCmd("git", ["clone", "--no-checkout", "--no-local", "-c", "core.hooksPath=/dev/null", opts.seedDir, cloneDir]);
    if (!cl.ok) return { ok: false, exit: 8, reason: `local clone failed: ${cl.stderr.trim()}`, pr: null, head: null, pushedHead: null, changedFiles: [] as string[], diffText: "" };
    const fe = await runCmd("git", ["-C", cloneDir, "-c", "core.hooksPath=/dev/null", "fetch", bundlePath, `${opts.branch}:refs/heads/${opts.branch}`]);
    if (!fe.ok) return { ok: false, exit: 8, reason: `bundle fetch failed: ${fe.stderr.trim()}`, pr: null, head: null, pushedHead: null, changedFiles: [] as string[], diffText: "" };

    const headRes = await runCmd("git", ["-C", cloneDir, "rev-parse", `refs/heads/${opts.branch}`]);
    const head = headRes.stdout.trim();
    // --no-renames -z ensures non-ASCII paths are unquoted and renames list both source and destination.
    const diffRes = await runCmd("git", ["-C", cloneDir, "diff", "--no-renames", "-z", "--name-only", `${opts.baseSha}...refs/heads/${opts.branch}`]);
    const changedFiles = parseNulPaths(diffRes.stdout);
    const fullDiffRes = await runCmd("git", ["-C", cloneDir, "diff", `${opts.baseSha}...refs/heads/${opts.branch}`]);
    const diffText = fullDiffRes.ok ? fullDiffRes.stdout : "";

    // Trusted gitleaks config read from authoritative `baseSha` (with Claude OAuth rule appended); scan all outgoing commits including merges.
    const trustedCfg = join(tmpDir, "gitleaks.toml");
    const baseCfgRes = await runCmd("git", ["-C", cloneDir, "show", `${opts.baseSha}:.gitleaks.toml`]);
    Deno.writeTextFileSync(trustedCfg, gitleaksConfigWithFactoryRules(baseCfgRes.ok ? baseCfgRes.stdout : ""));
    const gl = await runCmd("gitleaks", [
      "detect", "--source", cloneDir, "--log-opts", `--diff-merges=first-parent ${opts.baseSha}..refs/heads/${opts.branch}`,
      "--config", trustedCfg, "--gitleaks-ignore-path", "/dev/null", "--ignore-gitleaks-allow", "--no-banner",
    ]);
    // Also scan every outgoing commit patch (including binary via --text) + message for the literal sandbox Claude token and Claude OAuth/API patterns.
    const logRes = await runCmd("git", ["-C", cloneDir, "log", "--diff-merges=first-parent", "-p", "--text", "--format=%B", `${opts.baseSha}..refs/heads/${opts.branch}`]);
    const literalLeak = !logRes.ok || textContainsSecret(logRes.stdout, [opts.claudeToken]);
    const secretFindings = gl.ok && !literalLeak ? 0 : 1;

    // The factory's scoped token only (file or Keychain item, fine-grained, grants tested), as in publishVerified; never gh's own login.
    const [ghOwner, ghName] = opts.ghRepo.split("/");
    const token = await readScopedToken({ ghRepo: opts.ghRepo });
    if (!token) return { ok: false, exit: 8, reason: "no scoped token", pr: null, head, pushedHead: null, changedFiles, diffText };
    const caps = await checkTokenCapabilities({ owner: ghOwner, repo: ghName, token });
    if (!caps.ok) return { ok: false, exit: 8, reason: redactSecrets(`token refused: ${caps.reason}`, [token, opts.claudeToken]), pr: null, head, pushedHead: null, changedFiles, diffText };
    const askpass = join(tmpDir, "askpass.sh");
    Deno.writeTextFileSync(askpass, '#!/bin/sh\necho "$PRONTO_FACTORY_ASKPASS_TOKEN"\n', { mode: 0o700 });
    const extras = publishEnvExtras(token, askpass);
    const baseEnv = childEnvFrom((n) => Deno.env.get(n));
    const gitEnv = gitEnvFrom(baseEnv, extras.git);
    const ghEnv = { ...baseEnv, ...extras.gh };
    const secrets = [token, opts.claudeToken];

    // Ignore fork PRs (isCrossRepository) that happen to share the branch name.
    const prList = await runCmd("gh", ["pr", "list", "-R", opts.ghRepo, "--head", opts.branch, "--state", "open", "--json", "number,isCrossRepository"], { env: ghEnv, clearEnv: true });
    const ownPrs = prList.ok ? (JSON.parse(prList.stdout) as { number: number; isCrossRepository?: boolean }[]).filter((p) => !p.isCrossRepository) : [];
    const existing = ownPrs[0]?.number ?? null;

    const gate = checkPublish({ changedFiles, secretFindings, existingPr: existing });
    if (!gate.ok) return { ok: false, exit: 8, reason: gate.reason!, pr: existing, head, pushedHead: null, changedFiles, diffText };

    const pushUrl = `https://x-access-token@github.com/${opts.ghRepo}.git`;
    const pushArgs = ["-C", cloneDir, "-c", "core.hooksPath=/dev/null", ...credentialArgs(), "push"];
    if (opts.lastHead) pushArgs.push(`--force-with-lease=refs/heads/${opts.branch}:${opts.lastHead}`);
    pushArgs.push(pushUrl, `refs/heads/${opts.branch}:refs/heads/${opts.branch}`);
    const push = await runCmd("git", pushArgs, { env: gitEnv, clearEnv: true });
    if (!push.ok) return { ok: false, exit: 8, reason: redactSecrets(`git push failed: ${push.stderr.trim()}`, secrets), pr: existing, head, pushedHead: null, changedFiles, diffText };

    let prNumber: number | null = existing;
    if (gate.action === "create") {
      const safeTitle = redactSecrets(`${opts.key}: ${opts.title}`, [opts.claudeToken]);
      const prCreate = await runCmd("gh", [
        "pr", "create", "-R", opts.ghRepo,
        "--base", "main", "--head", opts.branch,
        "--title", safeTitle,
        "--body", `Automated factory run for ${opts.key}.\n\nHead: \`${head}\``,
      ], { env: ghEnv, clearEnv: true });
      if (!prCreate.ok) return { ok: false, exit: 8, reason: redactSecrets(`gh pr create failed: ${prCreate.stderr.trim()}`, secrets), pr: null, head, pushedHead: head, changedFiles, diffText };
      const m = /\/pull\/(\d+)/.exec(prCreate.stdout);
      prNumber = m ? Number(m[1]) : null;
    }
    return { ok: true, exit: 0, reason: null, pr: prNumber, head, pushedHead: head, changedFiles, diffText };
  } finally {
    await runCmd("docker", ["--context", opts.context, "rm", "-f", helper]);
    Deno.removeSync(tmpDir, { recursive: true });
  }
}

/** Step 6: runs Opus review on the exact local `origin/main...head` diff in a fresh container (extracting review transcripts
 * per pass so every pass counts toward caps), strips HTML comments from model text, and appends the marker only on PASS. */
async function runOpusReview(opts: {
  context: string;
  network: string;
  gatewayUrl: string;
  runtime: string;
  image: string;
  reviewCap: number;
  key: string;
  reviewN: number;
  leftAfterAttempt: number;
  ghRepo: string;
  prNumber: number;
  headSha: string;
  changedFiles: string[];
  diffText: string;
  claudeToken: string;
}) {
  if (!opts.diffText.trim()) {
    return { passed: false, passes: [] as { role: "code" | "security"; n: number; capUsd: number; costUsd: number | null; session: string | null; passed: boolean; reason: string | null }[] };
  }
  const securityRequired = needsSecurityReview(opts.changedFiles);

  // Each pass is capped at `reviewCap`, and at what is left of the issue and week caps after the passes before it.
  let reviewSpent = 0;
  const runPass = async (role: "code" | "security", passN: number, cap: number) => {
    const name = `factory-rev-${role}-${crypto.randomUUID().slice(0, 8)}`;
    const revVol = `factory-rev-vol-${opts.key.toLowerCase()}-${passN}-${role}`;
    const prompt = role === "code"
      ? `Code review for ${opts.key}. Review this PR diff for correctness, CUE/test rules, and regressions. End with an exact final line \`VERDICT: PASS\` or \`VERDICT: FAIL\`.\n\n` + opts.diffText
      : `Security review for ${opts.key}. Security review this PR diff for secrets, auth, permissions, egress, and user data isolation. End with an exact final line \`VERDICT: PASS\` or \`VERDICT: FAIL\`.\n\n` + opts.diffText;
    try {
      await runCmd("docker", ["--context", opts.context, "volume", "create", revVol]);
      const r = await runCmd("docker", [
        "--context", opts.context, "run", "-i", "--name", name,
        "--runtime", opts.runtime,
        "--network", opts.network,
        "--cap-drop", "ALL",
        "--security-opt", "no-new-privileges",
        "--dns", "0.0.0.0",
        "--cpus", "2", "--memory", "4g", "--pids-limit", "512",
        "-v", `${revVol}:/work`,
        "-e", "CLAUDE_CODE_OAUTH_TOKEN",
        "-e", "CLAUDE_CONFIG_DIR=/work/claude",
        "-e", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1",
        "-e", `HTTPS_PROXY=${opts.gatewayUrl}`,
        "-e", "NO_PROXY=localhost,127.0.0.1",
        opts.image,
        `mkdir -p /work/claude && claude -p --model opus --max-budget-usd ${cap} --output-format json --permission-mode bypassPermissions`,
      ], {
        env: { ...Deno.env.toObject(), CLAUDE_CODE_OAUTH_TOKEN: opts.claudeToken },
        stdinText: prompt,
      });
      await extractTranscriptsFromVolume(opts.context, revVol, "claude/projects", `factory-${opts.key}-review-${passN}-${role}`).catch(() => {});
      return parseClaudeResult(r.stdout, r.code);
    } finally {
      await runCmd("docker", ["--context", opts.context, "rm", "-f", name]);
      await runCmd("docker", ["--context", opts.context, "volume", "rm", "-f", revVol]).catch(() => {});
    }
  };

  const passes: { role: "code" | "security"; n: number; capUsd: number; costUsd: number | null; session: string | null; passed: boolean; reason: string | null }[] = [];
  const passCap = () => Math.min(opts.reviewCap, opts.leftAfterAttempt - reviewSpent);
  const codeCap = passCap();
  const codeRes = await runPass("code", opts.reviewN, codeCap);
  reviewSpent += codeRes.costUsd ?? codeCap;
  const codeVerdict = parseReviewVerdict(codeRes.text, opts.headSha);
  passes.push({ role: "code", n: opts.reviewN, capUsd: codeCap, costUsd: codeRes.costUsd, session: codeRes.session, passed: codeVerdict.passed, reason: codeVerdict.reason });

  let secPassed = false;
  let body = `### Factory Opus Code Review (${opts.headSha.slice(0, 8)})\n\n${redactSecrets(sanitizeReviewBody(codeRes.text), [opts.claudeToken])}`;
  const secCap = passCap();
  if (securityRequired && secCap > 0) {
    const secN = opts.reviewN + 1;
    const secRes = await runPass("security", secN, secCap);
    const secVerdict = parseReviewVerdict(secRes.text, opts.headSha);
    secPassed = secVerdict.passed;
    passes.push({ role: "security", n: secN, capUsd: secCap, costUsd: secRes.costUsd, session: secRes.session, passed: secPassed, reason: secVerdict.reason });
    body += `\n\n### Factory Opus Security Review\n\n${redactSecrets(sanitizeReviewBody(secRes.text), [opts.claudeToken])}`;
  }
  const verdict = parseReviewVerdict(codeRes.text, opts.headSha, { securityRequired, securityPassed: secPassed });
  if (verdict.passed && verdict.marker) {
    body += `\n\n${verdict.marker}`;
  }
  await runCmd("gh", ["pr", "comment", String(opts.prNumber), "-R", opts.ghRepo, "--body", redactSecrets(body, [opts.claudeToken])]);
  return { passed: verdict.passed, passes };
}

/** Runs `pronto-factory run <KEY>` or `pronto-factory fix <KEY>`. */
export async function executeJob(mode: "implement" | "fix", key: string, args: string[]): Promise<number> {
  const started = new Date().toISOString();
  const dbPath = flag(args, "--db") ?? DEFAULT_DB;
  const remoteContext = flag(args, "--on");
  const cliCapStr = flag(args, "--cap");
  const cliCap = cliCapStr !== null ? Number(cliCapStr) : null;
  if (cliCapStr !== null && (!Number.isFinite(cliCap) || cliCap! <= 0)) {
    console.error(`invalid --cap value: ${cliCapStr} (must be a positive number)`);
    return 2;
  }
  const repoDir = flag(args, "--repo") ?? Deno.cwd();
  const ghRepo = flag(args, "--gh-repo") ?? "bsoneca/pronto-plugins";
  const cliTitle = flag(args, "--title");
  const cliDesc = flag(args, "--description");
  const feedback = flag(args, "--feedback") ?? "Fix the review findings or failing CI checks on this branch.";
  const dryAdmit = args.includes("--dry-admit");

  // Step 1: Admit
  let loaded: Awaited<ReturnType<typeof loadUnifiedConfig>>;
  try {
    loaded = await loadUnifiedConfig();
  } catch (e) {
    console.error(`admit refused: ${e instanceof Error ? e.message : String(e)}`);
    return 3;
  }
  if (!loaded.exists || !loaded.config) {
    console.error(`admit refused: missing ${USER_CONFIG_CUE} (no local config, no job runs)`);
    return 3;
  }
  const cfg = loaded.config;

  await importAll(DEFAULT_PROJECTS, dbPath, null);
  const db = open(dbPath);
  const prior = attemptsForKey(db, key);
  const limitCheck = checkAttemptLimit(prior, mode, cfg.job);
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
  const mem = remoteContext ? { freeMemFrac: 1, swapGB: 0 } : await readMacMemory();
  const vms = remoteContext ? { foreignRunning: [] as string[], ownRunning: [] as string[] } : await listColimaVms(Object.keys(cfg.vm));
  const admit = checkAdmission({
    configExists: true,
    freeMemFrac: mem.freeMemFrac,
    swapGB: mem.swapGB,
    releaseHeld: remoteContext ? false : await isReleaseHeld(),
    foreignVms: vms.foreignRunning,
    cap: capDecision.cap,
    capReason: capDecision.reason,
    admit: cfg.admit,
  }, cfg.admit);

  if (!admit.admitted) {
    console.error(`admit refused: ${admit.reasons.join("; ")}`);
    return 3;
  }
  if (dryAdmit) {
    console.log(JSON.stringify({ key, mode, attempt: limitCheck.nextN, capUsd: capDecision.cap, issueSpent, weekSpent, admitted: true }, null, 2));
    return 0;
  }

  let issueInfo: { title: string; description: string };
  try {
    issueInfo = await loadIssueDetails(key, repoDir, cliTitle, cliDesc);
  } catch (e) {
    console.error((e as Error).message);
    return 3;
  }

  // Read Claude OAuth token before starting the VM so a missing Keychain item never leaves the VM up.
  let claudeToken: string;
  try {
    claudeToken = await readClaudeToken();
  } catch (e) {
    console.error((e as Error).message);
    return 3;
  }

  // Step 2: Start issue in devflow (claims engineer slot)
  if (mode === "implement" && !args.includes("--skip-devflow")) {
    const devflow = join(REPO_ROOT, "bin", "pronto-devflow");
    const st = await runCmd(devflow, ["start", repoDir, key]);
    if (!st.ok) {
      console.error(`devflow start ${key} failed: ${st.stderr.trim()}`);
      return 3;
    }
  }

  // Step 3: VM up (unless targeting a remote Docker-over-SSH context)
  let context = remoteContext ?? dockerContextName(cfg.vm.factory.profile);
  if (!remoteContext) {
    try {
      const up = await vmUp(cfg.vm.factory, { requireGvisor: cfg.job.containerRuntime === cfg.vm.factory.gvisorRuntime });
      context = up.context;
    } catch (e) {
      console.error(`vm start failed: ${(e as Error).message}`);
      return 4;
    }
  }

  // Step 4: Internal network + gateway + job container
  const attemptN = limitCheck.nextN;
  const reviewN = prior.filter((a) => a.kind === "review").length + 1;
  const slugBranch = branchName(key, issueInfo.title);
  const netName = `factory-${key.toLowerCase()}`;
  const gwName = `factory-gw-${key.toLowerCase()}-${attemptN}`;
  const jobName = `factory-job-${key.toLowerCase()}-${attemptN}`;
  const volName = `factory-vol-${key.toLowerCase()}`;
  const gatewayUrl = `http://${cfg.job.gatewayIp}:${cfg.job.gatewayPort}`;

  let exitCode = 6;
  let reason: string | null = null;
  let costUsd: number | null = null;
  let session: string | null = null;
  let prNumber: number | null = null;
  let headSha: string | null = null;
  let pushedHead: string | null = null;
  let cpuSec: number | null = null;
  let gibSec: number | null = null;

  const tmpDir = Deno.makeTempDirSync({ prefix: "factory-job-" });
  const attemptStartMs = Date.now();
  let claudeStarted = false;
  const t0 = performance.now();

  try {
    await runCmd("docker", ["--context", context, "network", "create", "--internal", "--subnet", cfg.job.gatewaySubnet, netName]);
    await runCmd("docker", ["--context", context, "volume", "create", volName]);

    // Create gateway, attach internal network at fixed IP, THEN start so gVisor (runsc) sees both interfaces at sandbox boot.
    const gwCreate = await runCmd("docker", [
      "--context", context, "create", "--name", gwName,
      "--runtime", cfg.job.containerRuntime,
      "--cap-drop", "ALL", "--security-opt", "no-new-privileges",
      "--cpus", "1", "--memory", "512m", "--pids-limit", "128",
      cfg.job.gatewayImage,
    ]);
    if (!gwCreate.ok) throw new Error(`gateway container create failed: ${gwCreate.stderr.trim()}`);
    const conn = await runCmd("docker", ["--context", context, "network", "connect", "--ip", cfg.job.gatewayIp, netName, gwName]);
    if (!conn.ok) throw new Error(`gateway network connect failed: ${conn.stderr.trim()}`);
    const gwStart = await runCmd("docker", ["--context", context, "start", gwName]);
    if (!gwStart.ok) throw new Error(`gateway container start failed: ${gwStart.stderr.trim()}`);

    const mainBundle = join(tmpDir, "main.bundle");
    const base = await prepareBaseBundle(repoDir, mainBundle, tmpDir);
    if (mode === "implement") {
      const seedName = `factory-seed-${crypto.randomUUID().slice(0, 8)}`;
      await runCmd("docker", [
        "--context", context, "create", "--name", seedName,
        "-v", `${volName}:/work`, cfg.job.image,
        `cd /work && rm -rf /work/repo && git clone -b main /tmp/main.bundle /work/repo && cd /work/repo && git checkout -B ${slugBranch} main && mkdir -p /work/claude`,
      ]);
      await runCmd("docker", ["--context", context, "cp", mainBundle, `${seedName}:/tmp/main.bundle`]);
      const seeded = await runCmd("docker", ["--context", context, "start", "-a", seedName]);
      await runCmd("docker", ["--context", context, "rm", "-f", seedName]);
      if (!seeded.ok) throw new Error(`volume seed failed: ${seeded.stderr.trim()}`);
    }

    // Resume only the most recent implement/fix session (never a --rm review session).
    const lastSession = prior.filter((a) => (a.kind === "implement" || a.kind === "fix") && a.session).at(-1)?.session ?? null;
    const prompt = mode === "implement"
      ? buildBrief({ key, title: issueInfo.title, description: issueInfo.description })
      : feedback;
    const claudeCmd = mode === "fix" && lastSession
      ? `claude -p --resume ${JSON.stringify(lastSession)} --model sonnet --max-budget-usd ${capDecision.cap} --output-format json --permission-mode bypassPermissions`
      : `claude -p --model sonnet --max-budget-usd ${capDecision.cap} --output-format json --permission-mode bypassPermissions`;
    // Capture cgroup CPU & peak memory onto the mounted volume (/work/.factory-compute.txt) before exit so gVisor overlay2 never hides it.
    const wrappedCmd = `rc=0; ${claudeCmd} || rc=$?; { cat /sys/fs/cgroup/cpu.stat 2>/dev/null || true; echo "memory_peak=$(cat /sys/fs/cgroup/memory.peak 2>/dev/null || echo 0)"; } > /work/.factory-compute.txt; exit $rc`;

    claudeStarted = true;
    const child = new Deno.Command("docker", {
      args: [
        "--context", context, "run", "-i", "--name", jobName,
        "--runtime", cfg.job.containerRuntime,
        "--network", netName,
        "--cap-drop", "ALL",
        "--security-opt", "no-new-privileges",
        "--dns", "0.0.0.0",
        "--cpus", String(cfg.job.cpu),
        "--memory", `${cfg.job.memoryGiB}g`,
        "--pids-limit", String(cfg.job.pids),
        "-v", `${volName}:/work`,
        "-w", cfg.job.workdir,
        "-e", "CLAUDE_CODE_OAUTH_TOKEN",
        "-e", `CLAUDE_CONFIG_DIR=${cfg.job.claudeConfigDir}`,
        "-e", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1",
        "-e", `HTTPS_PROXY=${gatewayUrl}`,
        "-e", "NO_PROXY=localhost,127.0.0.1",
        cfg.job.image,
        wrappedCmd,
      ],
      env: { ...Deno.env.toObject(), CLAUDE_CODE_OAUTH_TOKEN: claudeToken },
      stdin: "piped",
      stdout: "piped",
      stderr: "piped",
    }).spawn();

    const w = child.stdin.getWriter();
    await w.write(new TextEncoder().encode(prompt));
    await w.close();

    let evicted = false;
    let timedOut = false;
    const samples: { atMs: number; freeMemFrac: number; swapGB: number }[] = [];
    const deadlineMs = Date.now() + cfg.job.timeoutMin * 60_000;
    const watcher = setInterval(async () => {
      if (Date.now() > deadlineMs) {
        timedOut = true;
        await runCmd("docker", ["--context", context, "stop", "-t", "10", jobName]);
        return;
      }
      if (!remoteContext) {
        const m = await readMacMemory();
        if (m.freeMemFrac !== null && m.swapGB !== null) {
          samples.push({ atMs: Date.now(), freeMemFrac: m.freeMemFrac, swapGB: m.swapGB });
          const ev = shouldEvict(samples, cfg.evict);
          if (ev.evict) {
            evicted = true;
            reason = `evicted: ${ev.reason}`;
            await runCmd("docker", ["--context", context, "exec", jobName, "sh", "-c", "cd /work/repo && git -c user.name=pronto-factory -c user.email=factory@pronto.invalid add -A && git -c user.name=pronto-factory -c user.email=factory@pronto.invalid commit -m 'WIP: evicted under memory pressure' || true"]);
            await runCmd("docker", ["--context", context, "stop", "-t", "10", jobName]);
          }
        }
      }
    }, 5000);

    const out = await child.output();
    clearInterval(watcher);
    const elapsedSec = (performance.now() - t0) / 1000;
    const compute = await readContainerCompute(context, jobName, volName, elapsedSec);
    cpuSec = compute.cpuSec;
    gibSec = compute.gibSec;

    if (evicted) {
      exitCode = 7;
    } else if (timedOut) {
      exitCode = 7;
      reason = `timeout after ${cfg.job.timeoutMin} min`;
    } else if (compute.oom) {
      exitCode = 7;
      reason = "container OOM killed";
    } else {
      const parsed = parseClaudeResult(new TextDecoder().decode(out.stdout), out.code);
      exitCode = parsed.exit;
      reason = parsed.reason;
      costUsd = parsed.costUsd;
      session = parsed.session;
    }

    // Step 5: Publish on success
    if (exitCode === 0) {
      exitCode = 8;
      reason = "publish failed";
      const lastHead = lastPushedHead(prior);
      const pub = await publishWork({
        context, runtime: cfg.job.containerRuntime, volume: volName, key, branch: slugBranch,
        title: issueInfo.title, ghRepo, seedDir: base.seedDir, baseSha: base.baseSha, lastHead, claudeToken,
      });
      prNumber = pub.pr;
      headSha = pub.head;
      pushedHead = pub.pushedHead;
      exitCode = pub.exit;
      reason = pub.reason;
      if (pub.ok && prNumber && headSha) {
        // Step 6: Opus review in a fresh container per pass (FAIL is not an error: `fix` handles it)
        // A review pass is capped at what is left of the issue and week caps once this attempt's spend is counted.
        const spentNow = costUsd ?? capDecision.cap;
        const leftAfterAttempt = Math.min(cfg.caps.issue - issueSpent - spentNow, cfg.caps.week - weekSpent - spentNow);
        const reviewCap = Math.min(cfg.caps.review, leftAfterAttempt);
        const rev = reviewCap > 0 ? await runOpusReview({
          context,
          network: netName,
          gatewayUrl,
          runtime: cfg.job.containerRuntime,
          image: cfg.job.image,
          reviewCap,
          leftAfterAttempt,
          key,
          reviewN,
          ghRepo,
          prNumber,
          headSha,
          changedFiles: pub.changedFiles,
          diffText: pub.diffText,
          claudeToken,
        }) : { passed: false, passes: [] as { role: "code" | "security"; n: number; capUsd: number; costUsd: number | null; session: string | null; passed: boolean; reason: string | null }[] };
        if (reviewCap <= 0) console.error("review skipped: no issue or week cap left after this attempt");
        const rdb = open(dbPath);
        for (const p of rev.passes) {
          recordAttempt(rdb, {
            key, n: p.n, kind: "review", started: new Date().toISOString(), ended: new Date().toISOString(),
            cap_usd: p.capUsd, claude_cost_usd: p.costUsd, session: p.session,
            exit: p.passed ? 0 : 1, reason: p.passed ? null : redactSecrets(p.reason ?? `${p.role} review failed`, [claudeToken]),
            pr: prNumber, head: headSha,
          });
        }
        rdb.close();
      }
    }
  } finally {
    // Step 7: Clean (never skipped)
    await extractTranscriptsFromVolume(context, volName, "claude/projects", `factory-${key}-${mode === "fix" ? "fix-" : ""}${attemptN}`, DEFAULT_PROJECTS, attemptStartMs - 5000).catch(() => {});
    await runCmd("docker", ["--context", context, "rm", "-f", jobName, gwName]).catch(() => {});
    await runCmd("docker", ["--context", context, "network", "rm", netName]).catch(() => {});
    if (!remoteContext) {
      await vmDown(cfg.vm.factory.profile).catch(() => {});
    }
    const rdb = open(dbPath);
    recordAttempt(rdb, {
      key, n: attemptN, kind: mode, started, ended: new Date().toISOString(),
      cap_usd: capDecision.cap, claude_cost_usd: costUsd, session,
      exit: exitCode, reason: reason ? redactSecrets(reason, [claudeToken]) : null, pr: prNumber, head: headSha, pushed_head: pushedHead,
      cpu_sec: cpuSec, gib_sec: gibSec, claude_started: claudeStarted ? 1 : 0,
    });
    rdb.close();
    Deno.removeSync(tmpDir, { recursive: true });
  }

  console.log(JSON.stringify({ key, mode, attempt: attemptN, exit: exitCode, reason: reason ? redactSecrets(reason, [claudeToken]) : null, costUsd, session, pr: prNumber, head: headSha, cpuSec, gibSec }, null, 2));
  return exitCode;
}

export async function main(args: string[]): Promise<number> {
  const [verb, key, ...rest] = args;
  if ((verb !== "run" && verb !== "fix") || !key || !/^[A-Z]+-\d+$/i.test(key)) {
    console.error("usage: pronto-factory run <KEY> [--on <docker-context>] [--cap <usd>] [--dry-admit]\n       pronto-factory fix <KEY> [--feedback <text>] [--on <docker-context>] [--cap <usd>]");
    return 2;
  }
  return await executeJob(verb === "run" ? "implement" : "fix", key.toUpperCase(), rest);
}

if (import.meta.main) Deno.exit(await main(Deno.args));
