// Fix-first: a failed release's fix is the first work of the agent that fixes it (pronto's AGENTS.md), and
// the owner decided it is filed as a P1 bug that jumps the queue (2026-12-04). Pure rules; fixfirst_cli.ts
// files what they say, on the board, once.

/** How the name of a failed release's fix-first issue begins; queue.ts reads the same prefix to know one. */
export const FIX_FIRST_PREFIX = "fix-first: ";

/** The key of the issue a failed release files: one for each app and release, the commit's first 8 characters. */
export const fixFirstKey = (app, revision) => `release-failed:${app}:${String(revision).slice(0, 8)}`;

/** The issue a failed release files. `run` is `{app, revision, phase, notes?, culprit?}`: the revision is the commit
 * the run tried, `phase` where it failed (rehearse, preview, release, confirm...), `notes` the link of the run's
 * log or notes, `culprit` what the bisect named (`{pr?, sha?, url?}`). Priority is the board's word for P1. */
export const fixFirstIssue = (run) => {
  const rev = String(run.revision).slice(0, 8);
  const dedupKey = fixFirstKey(run.app, run.revision);
  const culprit = run.culprit
    ? `Culprit: ${[run.culprit.pr ? `PR #${run.culprit.pr}` : null, run.culprit.sha ? run.culprit.sha.slice(0, 8) : null, run.culprit.url ?? null].filter(Boolean).join(", ")}`
    : null;
  const body = [
    `The release of ${run.app} at ${rev} failed at ${run.phase}: nothing was released.`,
    run.notes ? `Notes: ${run.notes}` : null,
    culprit,
    "Its fix is the first work of the agent that takes it, through the same gate as any pull request.",
    `Dedup key: ${dedupKey}`,
  ].filter(Boolean).join("\n");
  return { name: `${FIX_FIRST_PREFIX}${run.app} release ${rev} failed at ${run.phase}`, priority: "high", type: "bug", dedupKey, body };
};

/** Whether an open issue already carries `key`: `issues` are `{name?, description_html?, open}`. A key is a whole word
 * (the next character is not a letter or a digit), so one release's key never matches another's. */
export const alreadyFiled = (issues, key) => {
  const re = new RegExp(`${key.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?![0-9A-Za-z])`);
  return issues.some((i) => i.open && re.test(`${i.name ?? ""}\n${i.description_html ?? ""}`));
};

/** Whether `revision` names a commit: 8 to 40 hex characters (the key takes its first 8). */
export const revisionOk = (revision) => /^[0-9a-f]{8,40}$/i.test(String(revision));

/** What a failed release does on a board holding `issues` (`{name?, description_html?, open}`): `known` when an open issue
 * carries this release's key, `comment` on the first open issue of another release of the same app (P1s do not pile up,
 * one failing release after another: the new revision and phase are added to it), else `file`. */
export const fixFirstPlan = (issues, issue) => {
  const app = issue.dedupKey.split(":")[1];
  const text = (i) => `${i.name ?? ""}\n${i.description_html ?? ""}`;
  const known = issues.find((i) => alreadyFiled([i], issue.dedupKey));
  if (known) return { action: "known", issue: known };
  const sameApp = issues.find((i) => i.open && text(i).includes(`release-failed:${app}:`));
  if (sameApp) return { action: "comment", issue: sameApp, text: `${issue.name}\nDedup key: ${issue.dedupKey}` };
  return { action: "file" };
};
