// Publish effects (gap 4): after Actor 2 verified a head, the controller pushes that branch from its own verify clone to the repo's
// origin and opens or updates the PR. Decisions and argument lists are pure in factory/publish.js.
import { join } from "node:path";
import { checkPublish, redactSecrets } from "./run.js";
import {
  buildPrBody, buildPrTitle, checkPrHeld, credentialArgs, parseGithubRemote, planPublish, prCreateArgs, prEditArgs,
  planHoldSteps, prViewHeldArgs, publishEnvExtras, pushArgs, gitEnvFrom,
} from "./publish.js";
import { checkTokenCapabilities, readScopedToken } from "./ghtoken.ts";
import { childEnvFrom } from "./substrate.js";

const RUN_TIMEOUT_MS = 120_000;

// Only the allow-listed environment (PATH, HOME, proxies, XDG dirs…) reaches git, gh and security: never the controller's tokens.
// Every command has a deadline (120 s unless given) and stops with the caller's signal: the child is killed, never waited on.
async function run(
  cmd: string, args: string[], env: Record<string, string> = childEnvFrom((n) => Deno.env.get(n)),
  o: { timeoutMs?: number; signal?: AbortSignal } = {},
) {
  const signal = AbortSignal.any([AbortSignal.timeout(o.timeoutMs ?? RUN_TIMEOUT_MS), ...(o.signal ? [o.signal] : [])]);
  const child = new Deno.Command(cmd, { args, env, clearEnv: true, stdin: "null", stdout: "piped", stderr: "piped" }).spawn();
  let onAbort = () => {};
  const stopped = new Promise<"stopped">((resolve) => {
    onAbort = () => {
      try { child.kill("SIGKILL"); } catch { /* already dead */ }
      child.stdout.cancel().catch(() => {});
      child.stderr.cancel().catch(() => {});
      resolve("stopped");
    };
    if (signal.aborted) onAbort(); else signal.addEventListener("abort", onAbort, { once: true });
  });
  const output = child.output();
  try {
    const res = await Promise.race([output, stopped]);
    if (res === "stopped") {
      output.catch(() => {});
      return { ok: false, stdout: "", stderr: `${cmd} ${signal.reason?.name === "TimeoutError" ? "timed out" : "was aborted"}` };
    }
    const dec = new TextDecoder();
    return { ok: res.success, stdout: dec.decode(res.stdout), stderr: dec.decode(res.stderr) };
  } finally {
    signal.removeEventListener("abort", onAbort);
  }
}

export type PublishResult = { ok: boolean; published: boolean; action: string; pr: number | null; pushedHead: string | null; reason: string | null };

/** Pushes `branch` (already verified at `verifiedHead` in `verifyClone`) and opens or updates its PR. Never throws: a failure is `ok: false`.
 * The token is never read into a log: the factory's scoped token goes only to the child's GIT_ASKPASS / GH_TOKEN env.
 * It is read from a file (`ghTokenFile`, else PRONTO_FACTORY_GH_TOKEN_FILE, even an empty name: a mounted Secret in the cluster); only when neither is set,
 * on a Mac, from the Keychain item. Its grants are tested (admin-only reads refused, dry-run push accepted) before any git or gh call carries it. Without a fine-grained token the publish fails closed ("no scoped token"); gh's own login is never used. */
export async function publishVerified(o: {
  repoDir: string; verifyClone: string; key: string; title: string; branch: string; verifiedHead: string; actor2Head: string | null;
  lastPushedHead: string | null; noPublish: boolean; claudeToken: string;
  /** Files the branch changes against main, and the admitted targets' folders: checkPublish refuses `.github/`, gate files and anything outside them before any push. */
  changedFiles: string[]; targets?: string[] | null;
  /** File holding the scoped GitHub token (a mounted Secret); defaults to PRONTO_FACTORY_GH_TOKEN_FILE. */
  ghTokenFile?: string;
  /** Stops the publish (the controller's publish phase deadline, eviction, a signal): children are killed. */
  signal?: AbortSignal;
  /** Called right after a successful push, so a later failure or a signal still records the pushed head. */
  onPushed?: (head: string) => void;
  body: { attempt: number; base?: string; steps: { name: string; code: number; durationMs?: number }[]; isolation: boolean; costUsd: number | null; ledgerCostUsd: number | null; model: string | null };
}): Promise<PublishResult> {
  const fail = (reason: string, pr: number | null = null, pushedHead: string | null = null): PublishResult =>
    ({ ok: false, published: false, action: "refuse", pr, pushedHead, reason: redactSecrets(`publish: ${reason}`, [o.claudeToken]) });
  if (o.noPublish) return { ok: true, published: false, action: "skip", pr: null, pushedHead: null, reason: null };
  const gate = checkPublish({ changedFiles: o.changedFiles, secretFindings: 0, existingPr: null, targets: o.targets ?? null });
  if (!gate.ok) return fail(gate.reason ?? "refused");
  const tmp = Deno.makeTempDirSync({ prefix: "factory-publish-" });
  try {
    const sig = { signal: o.signal };
    const remote = await run("git", ["-C", o.repoDir, "remote", "get-url", "origin"], undefined, sig);
    const ghRepo = remote.ok ? parseGithubRemote(remote.stdout.trim()) : null;
    if (!ghRepo) return fail("origin is not a GitHub remote");

    // Credentials: the factory's scoped token, from a file when one is named (the in-cluster path: file only, even an empty name), else on a Mac
    // from the Keychain. No token, or one that is not fine-grained, fails closed: gh's own login is the owner's broad token and is never consulted.
    const [owner, name] = ghRepo.split("/");
    const token = await readScopedToken({ ghRepo, tokenFile: o.ghTokenFile, signal: o.signal });
    if (!token) return fail("no scoped token");
    // What the token can do is tested before any git or gh call carries it, on every path (file or Keychain).
    const caps = await checkTokenCapabilities({ owner, repo: name, token, signal: o.signal });
    if (!caps.ok) return fail(`token refused: ${caps.reason}`);
    const base = childEnvFrom((n) => Deno.env.get(n));
    const credArgs = credentialArgs();
    const url = `https://x-access-token@github.com/${ghRepo}.git`;
    const secrets = [o.claudeToken, token];
    const askpass = join(tmp, "askpass.sh");
    Deno.writeTextFileSync(askpass, '#!/bin/sh\necho "$PRONTO_FACTORY_ASKPASS_TOKEN"\n', { mode: 0o700 });
    const extras = publishEnvExtras(token, askpass);
    const env = gitEnvFrom(base, extras.git); // git: the askpass and its token var only, no ssh, no user or system config
    const ghEnv = { ...base, ...extras.gh }; // gh: GH_TOKEN only
    const scrub = (s: string) => redactSecrets(s, secrets);

    const ls = await run("git", [...credArgs, "ls-remote", url, `refs/heads/${o.branch}`], env, sig);
    if (!ls.ok) return fail(`ls-remote failed: ${scrub(ls.stderr.trim())}`);
    const remoteHead = /^([0-9a-f]{40})\s/.exec(ls.stdout)?.[1] ?? null;

    const prList = await run("gh", ["pr", "list", "-R", ghRepo, "--head", o.branch, "--state", "open", "--json", "number,isCrossRepository"], ghEnv, sig);
    if (!prList.ok) return fail(`gh pr list failed: ${scrub(prList.stderr.trim())}`);
    // Fork PRs that happen to share the branch name are not ours.
    const own = (JSON.parse(prList.stdout || "[]") as { number: number; isCrossRepository?: boolean }[]).filter((p) => !p.isCrossRepository);
    const existingPr = own[0]?.number ?? null;

    const plan = planPublish({
      branch: o.branch, key: o.key, verifiedHead: o.verifiedHead, actor2Head: o.actor2Head, remoteHead,
      lastPushedHead: o.lastPushedHead, existingPr, noPublish: false,
    });
    if (plan.action === "refuse") return fail(plan.reason ?? "refused", existingPr);

    // An open PR is re-held before any push: an earlier ready or auto-merging PR would otherwise run the new head on the owner's runners.
    // What is needed is read first, so every command that runs and fails is a real failure.
    if (existingPr !== null) {
      const cur = await run("gh", prViewHeldArgs(ghRepo, existingPr), ghEnv, sig);
      if (!cur.ok) return fail(`gh pr view failed: ${scrub(cur.stderr.trim())}`, existingPr);
      let state: unknown;
      try { state = JSON.parse(cur.stdout); } catch { return fail("PR state unreadable before the re-hold", existingPr); }
      for (const args of planHoldSteps(state as Parameters<typeof planHoldSteps>[0], ghRepo, existingPr)) {
        const st = await run("gh", args, ghEnv, sig);
        if (!st.ok) return fail(`gh ${args[0]} ${args[1]} failed: ${scrub(st.stderr.trim())}`, existingPr);
      }
    }

    if (plan.push) {
      const push = await run("git", pushArgs(o.verifyClone, url, o.branch, plan.lease!, credArgs), env, { signal: o.signal, timeoutMs: 600_000 });
      if (!push.ok) return fail(`git push failed: ${scrub(push.stderr.trim())}`, existingPr);
      o.onPushed?.(o.verifiedHead);
    }
    const bodyFile = join(tmp, "body.md");
    Deno.writeTextFileSync(bodyFile, buildPrBody({ key: o.key, head: o.verifiedHead, ...o.body }, secrets));
    let pr: number | null = existingPr;
    if (existingPr !== null) {
      const ed = await run("gh", prEditArgs(ghRepo, existingPr, bodyFile), ghEnv, sig);
      if (!ed.ok) return fail(`gh pr edit failed: ${scrub(ed.stderr.trim())}`, existingPr, o.verifiedHead);
    } else {
      const cr = await run("gh", prCreateArgs(ghRepo, o.branch, buildPrTitle(o.key, o.title, secrets), bodyFile), ghEnv, sig);
      if (!cr.ok) return fail(`gh pr create failed: ${scrub(cr.stderr.trim())}`, null, o.verifiedHead);
      const m = /\/pull\/(\d+)/.exec(cr.stdout);
      pr = m ? Number(m[1]) : null;
    }
    if (pr === null) return fail("PR not held (number unknown)", null, o.verifiedHead);
    const view = await run("gh", prViewHeldArgs(ghRepo, pr), ghEnv, sig);
    const held = view.ok ? checkPrHeld(view.stdout) : { held: false, reason: `PR state unreadable: ${scrub(view.stderr.trim())}` };
    if (!held.held) return fail(held.reason ?? "PR not held", pr, o.verifiedHead);
    return { ok: true, published: true, action: plan.action, pr, pushedHead: o.verifiedHead, reason: null };
  } catch (e) {
    return fail((e as Error).message);
  } finally {
    try { Deno.removeSync(tmp, { recursive: true }); } catch { /* best effort */ }
  }
}
