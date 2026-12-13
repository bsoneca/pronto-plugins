// Publish step of the factory (gap 4): the pure decisions and argument lists for pushing a verified branch and opening its PR
// from the controller, outside the sandbox. Effects live in factory/publish.ts; tests in tests/unit/factory_publish.cue.
import { redactSecrets } from "./run.js";
import { substrate } from "./substrate.js";

const gh = substrate.ghToken;

/** `owner/repo` of a GitHub remote url (https or ssh), or null.
 * @param {string} url */
export function parseGithubRemote(url) {
  const m = /^(?:https:\/\/(?:[^@/]+@)?github\.com\/|git@github\.com:|ssh:\/\/git@github\.com\/)([A-Za-z0-9_.-]+)\/([A-Za-z0-9_.-]+?)(?:\.git)?\/?$/.exec(String(url ?? "").trim());
  return m ? `${m[1]}/${m[2]}` : null;
}

/** What to do with a verified branch.
 * - skip: `--no-publish`; refuse: a branch that is not `<key>/…`, or Actor 2 did not verify the head; noop: origin already has the head;
 * - create: origin has no such branch (the lease is empty: the push fails if one appears meanwhile);
 * - update: origin's head is the one the factory last pushed (the lease names it); otherwise refuse (someone else's branch).
 * `push` says whether a push is needed.
 * @param {{ branch: string, key: string, verifiedHead: string|null, actor2Head: string|null, remoteHead: string|null, lastPushedHead: string|null, existingPr?: number|null, noPublish?: boolean }} o */
export function planPublish(o) {
  const { branch, key, verifiedHead, actor2Head, remoteHead, lastPushedHead } = o;
  const ref = `refs/heads/${branch}`;
  const no = (action, reason) => ({ action, lease: null, reason, push: false });
  if (o.noPublish) return no("skip", "--no-publish");
  if (typeof branch !== "string" || branch === "main" || !new RegExp(`^${String(key).toLowerCase()}/[^\\s+:]+$`).test(branch)) {
    return no("refuse", `branch ${branch} is not ${String(key).toLowerCase()}/…`);
  }
  if (!verifiedHead || actor2Head !== verifiedHead) return no("refuse", `Actor 2 verified ${actor2Head ?? "no head"}, not ${verifiedHead ?? "the verified head"}`);
  if (remoteHead === null || remoteHead === undefined) return { action: "create", lease: `${ref}:`, reason: null, push: true };
  if (remoteHead === verifiedHead) return { action: "noop", lease: null, reason: null, push: false };
  if (lastPushedHead && remoteHead === lastPushedHead) return { action: "update", lease: `${ref}:${lastPushedHead}`, reason: null, push: true };
  return no("refuse", `origin/${branch} exists at ${remoteHead} and was not pushed by the factory`);
}

/** `git push` arguments: only `--force-with-lease=<lease>`, one plain refspec for the branch; never a force, a `+` refspec or main.
 * `credArgs` are `-c` options placed before the verb.
 * @param {string} dir @param {string} url @param {string} branch @param {string} lease @param {string[]} [credArgs] */
export function pushArgs(dir, url, branch, lease, credArgs = []) {
  if (branch === "main" || /^[+:]|\s/.test(branch)) throw new Error(`refusing to push branch ${branch}`);
  if (lease !== `refs/heads/${branch}:` && !new RegExp(`^refs/heads/${branch.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}:[0-9a-f]{40}$`).test(lease)) {
    throw new Error(`refusing a lease that is not for refs/heads/${branch}: ${lease}`);
  }
  return ["-C", dir, "-c", "core.hooksPath=/dev/null", ...credArgs, "push", `--force-with-lease=${lease}`, url, `refs/heads/${branch}:refs/heads/${branch}`];
}

/** `<KEY>: <title>`, redacted.
 * @param {string} key @param {string} title @param {string[]} [extraSecrets] */
export function buildPrTitle(key, title, extraSecrets = []) {
  return redactSecrets(`${key}: ${String(title ?? "").replace(/\s+/g, " ").trim()}`, extraSecrets);
}

/** A DRAFT PR held by `no-automerge`: never ready, never `--auto`. A ready PR would make pronto's gate.yml run Actor 1's code
 * (`./saytw generate/lint/test`) on the owner's self-hosted runners, outside gVisor; a reviewer marks it ready after reading the diff.
 * @param {string} repo @param {string} branch @param {string} title @param {string} bodyFile */
export function prCreateArgs(repo, branch, title, bodyFile) {
  return ["pr", "create", "-R", repo, "--draft", "--base", "main", "--head", branch, "--title", title, "--body-file", bodyFile, "--label", "no-automerge"];
}

/** @param {string} repo @param {number} pr @param {string} bodyFile */
export function prEditArgs(repo, pr, bodyFile) {
  return ["pr", "edit", String(pr), "-R", repo, "--body-file", bodyFile];
}

/** Update path, step 1: turn auto-merge off (only when the PR has an auto-merge request: see planHoldSteps).
 * @param {string} repo @param {number} pr */
export function prDisableAutoArgs(repo, pr) {
  return ["pr", "merge", String(pr), "-R", repo, "--disable-auto"];
}

/** Update path, step 2: the hold label (only when it is missing).
 * @param {string} repo @param {number} pr */
export function prHoldLabelArgs(repo, pr) {
  return ["pr", "edit", String(pr), "-R", repo, "--add-label", "no-automerge"];
}

/** Update path, step 3: back to draft (only when the PR is ready).
 * @param {string} repo @param {number} pr */
export function prUndoReadyArgs(repo, pr) {
  return ["pr", "ready", String(pr), "-R", repo, "--undo"];
}

/** Update path, before any push: the commands that bring an open PR back to held, from what `gh pr view --json isDraft,labels,autoMergeRequest` showed.
 * Only what is needed, in order (auto-merge off, the label, back to draft), so every command that runs and fails is a real failure.
 * @param {{ isDraft?: boolean, labels?: {name?: string}[], autoMergeRequest?: unknown }} view @param {string} repo @param {number} pr
 * @returns {string[][]} */
export function planHoldSteps(view, repo, pr) {
  const steps = [];
  if (view?.autoMergeRequest != null) steps.push(prDisableAutoArgs(repo, pr));
  if (!Array.isArray(view?.labels) || !view.labels.some((l) => l?.name === "no-automerge")) steps.push(prHoldLabelArgs(repo, pr));
  if (view?.isDraft !== true) steps.push(prUndoReadyArgs(repo, pr));
  return steps;
}

/** Actor 2's deadline in minutes: at least the sum of the gate steps' timeouts plus 10 min, capped at `capMin` (`runBudget.verifyMin`); `--verify-timeout-min` (`flagMin`, 0 when absent) can only raise it.
 * @param {{ timeoutMs: number }[]} steps @param {number} flagMin @param {number} [capMin] */
export function verifyDeadlineMin(steps, flagMin, capMin = substrate.controllerJob.runBudget.verifyMin) {
  const stepsMin = (steps ?? []).reduce((sum, st) => sum + Number(st?.timeoutMs ?? 0), 0) / 60_000 + 10;
  return Math.max(Number(flagMin) || 0, Math.min(stepsMin, capMin));
}

/** Reads the hold state back.
 * @param {string} repo @param {number} pr */
export function prViewHeldArgs(repo, pr) {
  return ["pr", "view", String(pr), "-R", repo, "--json", "isDraft,labels,autoMergeRequest"];
}

/** Whether `gh pr view --json isDraft,labels,autoMergeRequest` output shows the PR held: a draft, labelled `no-automerge`, no auto-merge request.
 * Anything unparseable is not held.
 * @param {string} json @returns {{ held: boolean, reason: string|null }} */
export function checkPrHeld(json) {
  let v;
  try { v = JSON.parse(json); } catch { return { held: false, reason: "PR state unreadable" }; }
  const miss = [];
  if (v?.isDraft !== true) miss.push("not a draft");
  if (!Array.isArray(v?.labels) || !v.labels.some((l) => l?.name === "no-automerge")) miss.push("no no-automerge label");
  if (v?.autoMergeRequest !== null && v?.autoMergeRequest !== undefined) miss.push("auto-merge requested");
  return miss.length ? { held: false, reason: `PR not held (${miss.join(", ")})` } : { held: true, reason: null };
}

/** `git -c` options that clear every inherited credential helper (global and github.com-scoped). Nothing is added: the scoped token reaches git
 * only through GIT_ASKPASS, and there is no `gh auth git-credential` fallback. */
export function credentialArgs() {
  return ["-c", "credential.helper=", "-c", "credential.https://github.com.helper="];
}

/** `<owner>-<repo>` as a Kubernetes name part: lowercase, anything but a-z 0-9 `-` becomes `-`.
 * @param {string} owner @param {string} repo */
function nameOf(owner, repo) {
  return `${owner}-${repo}`.toLowerCase().replace(/[^a-z0-9-]+/g, "-").replace(/^-+|-+$/g, "");
}

/** Keychain item holding the scoped token of `owner/repo`.
 * @param {string} owner @param {string} repo */
export function ghKeychainService(owner, repo) {
  return `${gh.keychainPrefix}-${owner}-${repo}`;
}

/** Where the scoped token is read from. A named file is the only source, even when its name is empty (an unreadable file then fails closed);
 * with none named, on a Mac, the Keychain item; anywhere else, nowhere.
 * @param {{ file?: string|null, os?: string }} o @returns {"file"|"keychain"|"none"} */
export function tokenSource(o) {
  if (o?.file !== undefined && o?.file !== null) return "file";
  return o?.os === "darwin" ? "keychain" : "none";
}

/** Admin-only reads (the token must be refused one of these: GitHub answers 403 or 404 to a fine-grained token without Administration or Secrets).
 * The repo's `permissions` field is the account's role, not the token's grants, so it proves nothing about the token.
 * @param {string} owner @param {string} repo */
export function adminProbePaths(owner, repo) {
  return [`/repos/${owner}/${repo}/actions/permissions`, `/repos/${owner}/${repo}/actions/secrets/public-key`];
}

/** `git push --dry-run` of the local HEAD to a throwaway branch name: it reaches git-receive-pack, which refuses a token without write access,
 * and sends nothing (no ref is created). `credArgs` clear the inherited helpers.
 * @param {string} dir @param {string} url @param {string[]} [credArgs] */
export function pushProbeArgs(dir, url, credArgs = []) {
  return ["-C", dir, "-c", "core.hooksPath=/dev/null", ...credArgs, "push", "--dry-run", url, "HEAD:refs/heads/pronto-factory-token-probe"];
}

/** Whether a token may be used or provisioned, from what it can do: fine-grained (`github_pat_` prefix, never a classic `ghp_`);
 * every admin-only read refused (403 or 404; a 2xx means admin or secrets access, anything else is unconfirmed and refused too);
 * and a `git push --dry-run` over https that succeeded.
 * @param {{ prefix?: string, adminStatuses?: (number|{ status: number, remaining?: string|null, retryAfter?: string|null })[]|null, pushDryRun?: { ok?: boolean }|null }} o @returns {{ ok: boolean, reason: string|null }} */
export function checkGhToken(o) {
  if (typeof o?.prefix !== "string" || !o.prefix.startsWith(gh.patPrefix)) return { ok: false, reason: `token is not a fine-grained ${gh.patPrefix}… token` };
  const st = o.adminStatuses;
  if (!Array.isArray(st) || st.length === 0) return { ok: false, reason: "token's admin access was not checked" };
  const rs = st.map((r) => (typeof r === "number" ? { status: r } : { status: r?.status, remaining: r?.remaining, retryAfter: r?.retryAfter }));
  if (rs.some((r) => Number.isInteger(r.status) && r.status >= 200 && r.status < 300)) return { ok: false, reason: "token has admin or secrets access on the repo" };
  // A 403 is a denial only when it is not a rate limit (no x-ratelimit-remaining of 0, no retry-after): a limited answer says nothing about the token.
  const limited = (r) => String(r.remaining ?? "") === "0" || (r.retryAfter !== undefined && r.retryAfter !== null && r.retryAfter !== "");
  if (!rs.every((r) => r.status === 404 || (r.status === 403 && !limited(r)))) return { ok: false, reason: "token's admin access could not be confirmed denied" };
  if (o.pushDryRun?.ok !== true) return { ok: false, reason: "token cannot push to the repo" };
  return { ok: true, reason: null };
}

/** The only extra environment git and gh get: git the askpass script and the token it echoes, gh `GH_TOKEN`; never each other's.
 * @param {string} token @param {string} askpass */
export function publishEnvExtras(token, askpass) {
  return {
    git: { GIT_TERMINAL_PROMPT: "0", GIT_ASKPASS: askpass, PRONTO_FACTORY_ASKPASS_TOKEN: token },
    gh: { GH_TOKEN: token },
  };
}

/** `kubectl apply` arguments for a Secret carrying a token: server-side, so no `last-applied-configuration` annotation copies the token;
 * `--force-conflicts` so a Secret first made by client-side apply (data owned by kubectl-client-side-apply) can be rotated.
 * `kubectl apply -f -` (client-side) would store the whole manifest, token included, in that annotation. */
export function secretApplyArgs() {
  return ["apply", "--server-side", "--force-conflicts", "--field-manager=pronto-factory", "-f", "-"];
}

/** Removes the `last-applied-configuration` annotation an earlier client-side apply left holding the old token; run before `secretApplyArgs`.
 * @param {string} name @param {string} namespace */
export function secretAnnotationClearArgs(name, namespace) {
  return ["annotate", "secret", name, "-n", namespace, "kubectl.kubernetes.io/last-applied-configuration-"];
}

/** Whether clearing the annotation may go on to the apply: it worked, or the Secret is not there yet (NotFound).
 * @param {{ ok: boolean, stderr?: string }} r */
export function annotationClearTolerated(r) {
  return r?.ok === true || /NotFound|not found/i.test(String(r?.stderr ?? ""));
}

/** The environment git gets: the allow-listed base without any ssh agent or ssh command, no user or system git config (so no `insteadOf`
 * rewrite can swap the https URL and token for an SSH key), plus `extra` (askpass and its token var).
 * @param {Record<string, string>} base @param {Record<string, string>} extra */
export function gitEnvFrom(base, extra = {}) {
  const env = { ...base };
  delete env.SSH_AUTH_SOCK;
  delete env.GIT_SSH_COMMAND;
  return { ...env, GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1", ...extra };
}

/** The Secret of the scoped token, without the token: provision-gh-secret adds `stringData` on stdin.
 * @param {string} owner @param {string} repo */
export function ghSecretManifest(owner, repo) {
  return {
    apiVersion: "v1",
    kind: "Secret",
    metadata: {
      name: `${gh.secretPrefix}-${nameOf(owner, repo)}`.slice(0, 253).replace(/-+$/, ""),
      namespace: gh.namespace,
      labels: { "app.kubernetes.io/managed-by": "pronto-factory" },
    },
    type: "Opaque",
  };
}

const cell = (s) => String(s).replaceAll("|", "\\|").replace(/\s+/g, " ").trim();

/** The PR body: each gate step with its exit and duration, the head, what verified it, the hold; redacted.
 * @param {{ key: string, attempt?: number, base?: string, head: string, steps: {name: string, code: number, durationMs?: number}[], isolation?: boolean, costUsd?: number|null, ledgerCostUsd?: number|null, model?: string|null }} o
 * @param {string[]} [extraSecrets] */
export function buildPrBody(o, extraSecrets = []) {
  const rows = (o.steps ?? []).map((s) => `| \`${cell(s.name)}\` | ${s.code} | ${s.durationMs === undefined ? "n/a" : `${(s.durationMs / 1000).toFixed(1)} s`} |`);
  const lines = [
    `Automated factory run for ${o.key}${o.attempt ? ` (attempt ${o.attempt})` : ""}.`,
    "",
    `Head: \`${o.head}\`${o.base ? ` on \`${o.base}\`` : ""}`,
    o.model ? `Model: ${o.model}` : "",
    o.costUsd !== null && o.costUsd !== undefined ? `Cost: $${Number(o.costUsd).toFixed(2)} (Claude)${o.ledgerCostUsd !== null && o.ledgerCostUsd !== undefined ? `, $${Number(o.ledgerCostUsd).toFixed(2)} (ledger)` : ""}` : "",
    "",
    "| Gate step | Exit | Duration |",
    "|---|---|---|",
    ...rows,
    "",
    `Actor 2 reported these results from a gVisor actor with no egress${o.isolation === false ? " (isolation NOT proven)" : ", isolation probes passed"}.`,
    "Held: draft + `no-automerge`; mark ready only after reading the diff — ready runs this code on the owner's runners.",
    "Actor 2 ran this branch's own code: these exits are evidence, not proof; review the diff of tests/, bayt.cue and .task/ too.",
    "",
    "Co-Authored-By: Claude <noreply@anthropic.com>",
  ].filter((l, i, a) => l !== "" || a[i - 1] !== "");
  return redactSecrets(lines.join("\n"), extraSecrets);
}
