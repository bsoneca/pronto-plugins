// The scoped GitHub token's effects, shared by every path that uses it (publishVerified, `fix`'s publishWork, provision-gh-secret):
// reading it, and testing what it can do. Decisions are pure in factory/publish.js.
import { join } from "node:path";
import { redactSecrets } from "./run.js";
import { adminProbePaths, checkGhToken, credentialArgs, ghKeychainService, gitEnvFrom, pushProbeArgs, tokenSource } from "./publish.js";
import { childEnvFrom, substrate } from "./substrate.js";

const PROBE_TIMEOUT_MS = 60_000;

async function exec(cmd: string, args: string[], env: Record<string, string>, signal?: AbortSignal) {
  const sig = AbortSignal.any([AbortSignal.timeout(PROBE_TIMEOUT_MS), ...(signal ? [signal] : [])]);
  try {
    const out = await new Deno.Command(cmd, { args, env, clearEnv: true, stdin: "null", stdout: "piped", stderr: "piped", signal: sig }).output();
    const dec = new TextDecoder();
    return { ok: out.success, stdout: dec.decode(out.stdout), stderr: dec.decode(out.stderr) };
  } catch (e) {
    return { ok: false, stdout: "", stderr: `${cmd} failed: ${(e as Error).message}` };
  }
}

/** The scoped token of `ghRepo` (`owner/repo`), or "" (fail closed). A named file (`tokenFile`, else PRONTO_FACTORY_GH_TOKEN_FILE, even an empty
 * name) is the only source; with none named, on a Mac, the Keychain item `ghKeychainService(owner, repo)`. Never a login, never another item.
 * Whatever is read must start with `github_pat_`. */
export async function readScopedToken(o: { ghRepo: string; tokenFile?: string | null; signal?: AbortSignal }): Promise<string> {
  const [owner, name] = o.ghRepo.split("/");
  const file = o.tokenFile ?? Deno.env.get("PRONTO_FACTORY_GH_TOKEN_FILE");
  const source = tokenSource({ file, os: Deno.build.os });
  let token = "";
  if (source === "file") {
    try { token = Deno.readTextFileSync(file as string).trim(); } catch { /* absent: fails closed */ }
  } else if (source === "keychain") {
    const kc = await exec("security", ["find-generic-password", "-s", ghKeychainService(owner, name), "-w"], childEnvFrom((n) => Deno.env.get(n)), o.signal);
    if (kc.ok) token = kc.stdout.trim();
  }
  return token.startsWith(substrate.ghToken.patPrefix) ? token : "";
}

/** Tests what `token` can do on `owner/repo` (GitHub's `permissions` field reports the account's role, so it is not used): the admin-only reads
 * must be refused and a dry-run `git push` over https must be accepted. The token travels in a header and git's askpass env only, never argv.
 * Must run before the token is used for anything else. */
export async function checkTokenCapabilities(o: { owner: string; repo: string; token: string; signal?: AbortSignal }): Promise<{ ok: boolean; reason: string | null }> {
  const scrub = (s: string) => redactSecrets(s, [o.token]);
  const tmp = Deno.makeTempDirSync({ prefix: "factory-tokencheck-" });
  try {
    const adminStatuses: ({ status: number; remaining?: string | null; retryAfter?: string | null })[] = [];
    for (const path of adminProbePaths(o.owner, o.repo)) {
      try {
        const res = await fetch(`https://api.github.com${path}`, {
          headers: { authorization: `Bearer ${o.token}`, accept: "application/vnd.github+json", "x-github-api-version": "2022-11-28" },
          signal: AbortSignal.any([AbortSignal.timeout(30_000), ...(o.signal ? [o.signal] : [])]),
        });
        await res.body?.cancel();
        adminStatuses.push({ status: res.status, remaining: res.headers.get("x-ratelimit-remaining"), retryAfter: res.headers.get("retry-after") });
      } catch {
        adminStatuses.push({ status: 0 });
      }
    }
    const askpass = join(tmp, "askpass.sh");
    Deno.writeTextFileSync(askpass, '#!/bin/sh\necho "$PRONTO_FACTORY_ASKPASS_TOKEN"\n', { mode: 0o700 });
    const env = gitEnvFrom(childEnvFrom((n) => Deno.env.get(n)), { GIT_TERMINAL_PROMPT: "0", GIT_ASKPASS: askpass, PRONTO_FACTORY_ASKPASS_TOKEN: o.token });
    const repoDir = join(tmp, "probe");
    const init = await exec("git", ["init", "-q", repoDir], env, o.signal);
    const commit = init.ok
      ? await exec("git", ["-C", repoDir, "-c", "user.name=probe", "-c", "user.email=probe@localhost", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-q", "--allow-empty", "-m", "probe"], env, o.signal)
      : init;
    const dry = commit.ok
      ? await exec("git", pushProbeArgs(repoDir, `https://x-access-token@github.com/${o.owner}/${o.repo}.git`, credentialArgs()), env, o.signal)
      : commit;
    const verdict = checkGhToken({ prefix: o.token.slice(0, substrate.ghToken.patPrefix.length), adminStatuses, pushDryRun: { ok: dry.ok } });
    return verdict.ok ? verdict : { ok: false, reason: scrub(`${verdict.reason}${dry.ok ? "" : `: ${dry.stderr.trim().split("\n").slice(-2).join(" ")}`}`) };
  } finally {
    try { Deno.removeSync(tmp, { recursive: true }); } catch { /* best effort */ }
  }
}
