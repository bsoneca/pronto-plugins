// A failed release's fix-first issue (fixfirst.js), filed on the dev flow's board:
//   deno run -A devflow/fixfirst_cli.ts <repo> <app> <revision> <phase> [--notes <url>] [--culprit <PR number>] [--dry]
// <repo> is the repository with the flow's devflow/devflow.cue (bsoneca/pronto). It files a P1 bug in the app's
// module (the board's lanes then place it, and queue.jump puts it first), once: when an open issue carries the
// release's dedup key nothing is filed, and when an open issue covers another release of the app it gets a comment
// instead, so P1s do not pile up. Exits: 0 filed, commented or known, and when the repository has no devflow/devflow.cue
// (no board); 1 when the flow has a board it could not use (no token, a failed call), said on stderr; 2 for a usage
// error (a revision shorter than 8 hex characters, a flag it does not know, a non-numeric --culprit). It never changes a
// run's outcome: release-cron calls it as a run ends failed. --dry files nothing and prints what it would.
import { esc } from "./board/board.ts";
import { flagsOf } from "../intents/shell.ts";
import { fixFirstIssue, fixFirstPlan, revisionOk } from "./fixfirst.js";
import { contextOf, file } from "./queue.ts";
import { boardOf, devflowOf } from "./spec.ts";

const usage = (why: string) => {
  console.error(`fixfirst_cli.ts: ${why}\nusage: fixfirst_cli.ts <repo> <app> <revision> <phase> [--notes <url>] [--culprit <PR number>] [--dry]`);
  Deno.exit(2);
};
const [repoArg, app, revision, phase, ...rest] = Deno.args;
if (!repoArg || !app || !revision || !phase) usage("a repository, an app, a revision and a phase");
if (!revisionOk(revision)) usage(`${revision} is not a commit: 8 to 40 hex characters`);
let f: Record<string, string> = {};
try {
  f = flagsOf(rest);
} catch (e) {
  usage((e as Error).message);
}
for (const k of Object.keys(f)) if (!["notes", "culprit", "dry"].includes(k)) usage(`no flag --${k}`);
if (f.culprit !== undefined && !/^\d+$/.test(f.culprit)) usage("--culprit is a pull request number");
try {
  const issue = fixFirstIssue({ app, revision, phase, notes: f.notes, culprit: f.culprit ? { pr: Number(f.culprit) } : undefined });
  const flow = await devflowOf(await Deno.realPath(repoArg));
  if (!flow) {
    console.log(`fix-first: no board configured: ${issue.dedupKey} not filed`);
    Deno.exit(0);
  }
  const b = await boardOf(flow);
  if (!b) {
    console.error(`fix-first: the flow has a board but no token (PLANE_TOKEN, or Secret Manager's): ${issue.dedupKey} not filed`);
    Deno.exit(1);
  }
  const ctx = await contextOf(b.board, flow, b.project, false);
  const open = (await b.board.issues(b.project)).map((i) => ({ ...i, open: !["done", "cancelled"].includes(ctx.roleAt(i.state) ?? "") }));
  const plan = fixFirstPlan(open, issue);
  if (plan.action === "known") {
    console.log(`fix-first: ${ctx.key(plan.issue)} covers ${issue.dedupKey} already`);
  } else if (plan.action === "comment") {
    const covers = ctx.key(plan.issue);
    const said = (await b.board.comments(b.project, plan.issue.id)).some((c) => c.html.includes(issue.dedupKey));
    if (f.dry === "true") console.log(`fix-first: would comment on ${covers}, which covers another release of ${app}`);
    else if (said) console.log(`fix-first: ${covers} covers ${issue.dedupKey} already`);
    else {
      await b.board.comment(b.project, plan.issue.id, `<p>${esc(String((plan as { text?: string }).text)).replace(/\n/g, "<br>")}</p>`);
      console.log(`fix-first: ${covers} covers another release of ${app}: commented, nothing filed`);
    }
  } else if (f.dry === "true") {
    console.log(`fix-first: would file "${issue.name}" (P1 ${issue.type})`);
  } else {
    const r = await file(b.board, ctx, { title: issue.name, app, bug: true, priority: "P1", body: issue.body });
    console.log(`fix-first: ${r.key} filed in ${r.state}${r.module ? `, module ${r.module}` : ` (no module ${app})`}`);
  }
} catch (e) {
  console.error(`fix-first: not filed (${(e as Error).message.split("\n")[0]})`);
  Deno.exit(1);
}
