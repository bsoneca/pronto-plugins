// Publish effects (gap 4): after Actor 2 verified a head, the controller pushes that branch from its own verify clone to the repo's
// origin and opens or updates the PR. Decisions and argument lists are pure in factory/publish.js.
import { join } from "node:path";
import { redactSecrets } from "./run.js";
import {
  buildPrBody, buildPrTitle, checkPrHeld, credentialArgs, parseGithubRemote, planPublish, prCreateArgs, prDisableAutoArgs, prEditArgs,
  prHoldLabelArgs, prUndoReadyArgs, prViewHeldArgs, pushArgs,
} from "./publish.js";
import { childEnvFrom } from "./substrate.js";

// Only the allow-listed environment (PATH, HOME, proxies, XDG dirs…) reaches git, gh and security: never the controller's tokens.
async function run(cmd: string, args: string[], env: Record<string, string> = childEnvFrom((n) => Deno.env.get(n))) {
  const out = await new Deno.Command(cmd, { args, env, clearEnv: true, stdin: "null", stdout: "piped", stderr: "piped" }).output();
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
  /** Called right after a successful push, so a later failure or a signal still records the pushed head. */
  onPushed?: (head: string) => void;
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
    const env: Record<string, string> = childEnvFrom((n) => Deno.env.get(n), { GIT_TERMINAL_PROMPT: "0" });
    let credArgs = credentialArgs(false);
    let url = `https://github.com/${ghRepo}.git`;
    let secrets = [o.claudeToken];
    if (kc.ok && kc.stdout.trim()) {
      const askpass = join(tmp, "askpass.sh");
      Deno.writeTextFileSync(askpass, '#!/bin/sh\necho "$PRONTO_FACTORY_ASKPASS_TOKEN"\n', { mode: 0o700 });
      env.GIT_ASKPASS = askpass;
      env.PRONTO_FACTORY_ASKPASS_TOKEN = kc.stdout.trim();
      env.GH_TOKEN = kc.stdout.trim();
      credArgs = credentialArgs(true);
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

    // An open PR is re-held before any push: an earlier ready or auto-merging PR would otherwise run the new head on the owner's runners.
    if (existingPr !== null) {
      const da = await run("gh", prDisableAutoArgs(ghRepo, existingPr), env);
      if (!da.ok && !/not enabled|not.*auto.?merge|auto-merge is not/i.test(da.stderr)) return fail(`gh pr merge --disable-auto failed: ${scrub(da.stderr.trim())}`, existingPr);
      const lb = await run("gh", prHoldLabelArgs(ghRepo, existingPr), env);
      if (!lb.ok) return fail(`gh pr edit --add-label failed: ${scrub(lb.stderr.trim())}`, existingPr);
      const un = await run("gh", prUndoReadyArgs(ghRepo, existingPr), env);
      if (!un.ok && !/already.*draft|is a draft/i.test(un.stderr)) return fail(`gh pr ready --undo failed: ${scrub(un.stderr.trim())}`, existingPr);
    }

    if (plan.push) {
      const push = await run("git", pushArgs(o.verifyClone, url, o.branch, plan.lease!, credArgs), env);
      if (!push.ok) return fail(`git push failed: ${scrub(push.stderr.trim())}`, existingPr);
      o.onPushed?.(o.verifiedHead);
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
    if (pr === null) return fail("PR not held (number unknown)", null, o.verifiedHead);
    const view = await run("gh", prViewHeldArgs(ghRepo, pr), env);
    const held = view.ok ? checkPrHeld(view.stdout) : { held: false, reason: `PR state unreadable: ${scrub(view.stderr.trim())}` };
    if (!held.held) return fail(held.reason ?? "PR not held", pr, o.verifiedHead);
    return { ok: true, published: true, action: plan.action, pr, pushedHead: o.verifiedHead, reason: null };
  } catch (e) {
    return fail((e as Error).message);
  } finally {
    try { Deno.removeSync(tmp, { recursive: true }); } catch { /* best effort */ }
  }
}
