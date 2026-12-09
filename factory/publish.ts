// Publish effects (gap 4): after Actor 2 verified a head, the controller pushes that branch from its own verify clone to the repo's
// origin and opens or updates the PR. Decisions and argument lists are pure in factory/publish.js.
import { join } from "node:path";
import { redactSecrets } from "./run.js";
import { buildPrBody, buildPrTitle, parseGithubRemote, planPublish, prCreateArgs, prEditArgs, pushArgs } from "./publish.js";

async function run(cmd: string, args: string[], env?: Record<string, string>) {
  const out = await new Deno.Command(cmd, { args, env, stdin: "null", stdout: "piped", stderr: "piped" }).output();
  const dec = new TextDecoder();
  return { ok: out.success, stdout: dec.decode(out.stdout), stderr: dec.decode(out.stderr) };
}

export type PublishResult = { ok: boolean; published: boolean; action: string; pr: number | null; pushedHead: string | null; reason: string | null };

/** Pushes `branch` (already verified at `verifiedHead` in `verifyClone`) and opens or updates its PR. Never throws: a failure is `ok: false`.
 * The token is never read into a log: the factory's Keychain token (when that item exists) goes only to the child's GIT_ASKPASS / GH_TOKEN env;
 * otherwise git asks `gh auth git-credential`. */
export async function publishVerified(o: {
  repoDir: string; verifyClone: string; key: string; title: string; branch: string; verifiedHead: string; actor2Head: string | null;
  lastPushedHead: string | null; noPublish: boolean; claudeToken: string;
  body: { attempt: number; base?: string; steps: { name: string; code: number; durationMs?: number }[]; isolation: boolean; costUsd: number | null; ledgerCostUsd: number | null; model: string | null };
}): Promise<PublishResult> {
  const fail = (reason: string, pr: number | null = null, pushedHead: string | null = null): PublishResult =>
    ({ ok: false, published: false, action: "refuse", pr, pushedHead, reason: redactSecrets(`publish: ${reason}`, [o.claudeToken]) });
  if (o.noPublish) return { ok: true, published: false, action: "skip", pr: null, pushedHead: null, reason: null };
  const tmp = Deno.makeTempDirSync({ prefix: "factory-publish-" });
  try {
    const remote = await run("git", ["-C", o.repoDir, "remote", "get-url", "origin"]);
    const ghRepo = remote.ok ? parseGithubRemote(remote.stdout.trim()) : null;
    if (!ghRepo) return fail("origin is not a GitHub remote");

    // Credentials: the factory token from the Keychain when its item exists, else gh's own credential helper (no token read here).
    const service = Deno.env.get("PRONTO_FACTORY_GIT_KEYCHAIN") ?? `pronto-factory-gh-${ghRepo.replace("/", "-")}`;
    const kc = await run("security", ["find-generic-password", "-s", service, "-w"]).catch(() => ({ ok: false, stdout: "", stderr: "" }));
    const env: Record<string, string> = { ...Deno.env.toObject(), GIT_TERMINAL_PROMPT: "0" };
    let credArgs = ["-c", "credential.helper=", "-c", "credential.helper=!gh auth git-credential"];
    let url = `https://github.com/${ghRepo}.git`;
    let secrets = [o.claudeToken];
    if (kc.ok && kc.stdout.trim()) {
      const askpass = join(tmp, "askpass.sh");
      Deno.writeTextFileSync(askpass, '#!/bin/sh\necho "$PRONTO_FACTORY_ASKPASS_TOKEN"\n', { mode: 0o700 });
      env.GIT_ASKPASS = askpass;
      env.PRONTO_FACTORY_ASKPASS_TOKEN = kc.stdout.trim();
      env.GH_TOKEN = kc.stdout.trim();
      credArgs = [];
      url = `https://x-access-token@github.com/${ghRepo}.git`;
      secrets = [...secrets, kc.stdout.trim()];
    }
    const scrub = (s: string) => redactSecrets(s, secrets);

    const ls = await run("git", [...credArgs, "ls-remote", url, `refs/heads/${o.branch}`], env);
    if (!ls.ok) return fail(`ls-remote failed: ${scrub(ls.stderr.trim())}`);
    const remoteHead = /^([0-9a-f]{40})\s/.exec(ls.stdout)?.[1] ?? null;

    const prList = await run("gh", ["pr", "list", "-R", ghRepo, "--head", o.branch, "--state", "open", "--json", "number,isCrossRepository"], env);
    if (!prList.ok) return fail(`gh pr list failed: ${scrub(prList.stderr.trim())}`);
    // Fork PRs that happen to share the branch name are not ours.
    const own = (JSON.parse(prList.stdout || "[]") as { number: number; isCrossRepository?: boolean }[]).filter((p) => !p.isCrossRepository);
    const existingPr = own[0]?.number ?? null;

    const plan = planPublish({
      branch: o.branch, key: o.key, verifiedHead: o.verifiedHead, actor2Head: o.actor2Head, remoteHead,
      lastPushedHead: o.lastPushedHead, existingPr, noPublish: false,
    });
    if (plan.action === "refuse") return fail(plan.reason ?? "refused", existingPr);

    if (plan.push) {
      const push = await run("git", pushArgs(o.verifyClone, url, o.branch, plan.lease!, credArgs), env);
      if (!push.ok) return fail(`git push failed: ${scrub(push.stderr.trim())}`, existingPr);
    }
    const bodyFile = join(tmp, "body.md");
    Deno.writeTextFileSync(bodyFile, buildPrBody({ key: o.key, head: o.verifiedHead, ...o.body }, secrets));
    let pr: number | null = existingPr;
    if (existingPr !== null) {
      const ed = await run("gh", prEditArgs(ghRepo, existingPr, bodyFile), env);
      if (!ed.ok) return fail(`gh pr edit failed: ${scrub(ed.stderr.trim())}`, existingPr, o.verifiedHead);
    } else {
      const cr = await run("gh", prCreateArgs(ghRepo, o.branch, buildPrTitle(o.key, o.title, secrets), bodyFile), env);
      if (!cr.ok) return fail(`gh pr create failed: ${scrub(cr.stderr.trim())}`, null, o.verifiedHead);
      const m = /\/pull\/(\d+)/.exec(cr.stdout);
      pr = m ? Number(m[1]) : null;
    }
    return { ok: true, published: true, action: plan.action, pr, pushedHead: o.verifiedHead, reason: null };
  } catch (e) {
    return fail((e as Error).message);
  } finally {
    try { Deno.removeSync(tmp, { recursive: true }); } catch { /* best effort */ }
  }
}
