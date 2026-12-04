// Fix-first: a failed release's fix is the first work of the agent that fixes it (pronto's AGENTS.md), and
// the owner decided it is filed as a P1 bug that jumps the queue (2026-12-04). Pure rules; fixfirst_cli.ts
// files what they say, on the board, once.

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
  return { name: `fix-first: ${run.app} release ${rev} failed at ${run.phase}`, priority: "high", type: "bug", dedupKey, body };
};

/** Whether an open issue already carries `key`: `issues` are `{name?, description_html?, open}`. A key is a whole word
 * (the next character is not a letter or a digit), so one release's key never matches another's. */
export const alreadyFiled = (issues, key) => {
  const re = new RegExp(`${key.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?![0-9A-Za-z])`);
  return issues.some((i) => i.open && re.test(`${i.name ?? ""}\n${i.description_html ?? ""}`));
};
