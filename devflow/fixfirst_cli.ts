// A failed release's fix-first issue (fixfirst.js), filed on the dev flow's board:
//   deno run -A devflow/fixfirst_cli.ts <repo> <app> <revision> <phase> [--notes <url>] [--culprit <PR number>] [--dry]
// <repo> is the repository with the flow's devflow/devflow.cue (bsoneca/pronto). It files a P1 bug in the app's
// module (the board's lanes then place it, and queue.jump puts it first) only when the flow has a board with a
// token, and only when no open issue carries the release's dedup key: filed once. With no board it says so and
// exits 0, and it never throws at its caller: release-cron calls it as a run ends failed, and a failed filing is said
// and exits 1 without changing the run's outcome. --dry files nothing and prints what it would.
import { flagsOf } from "../intents/shell.ts";
import { alreadyFiled, fixFirstIssue } from "./fixfirst.js";
import { contextOf, file } from "./queue.ts";
import { boardOf, devflowOf } from "./spec.ts";

const [repoArg, app, revision, phase, ...rest] = Deno.args;
if (!repoArg || !app || !revision || !phase) {
  console.error("usage: fixfirst_cli.ts <repo> <app> <revision> <phase> [--notes <url>] [--culprit <PR number>] [--dry]");
  Deno.exit(2);
}
try {
  const f = flagsOf(rest);
  const issue = fixFirstIssue({ app, revision, phase, notes: f.notes, culprit: f.culprit ? { pr: Number(f.culprit) } : undefined });
  const flow = await devflowOf(await Deno.realPath(repoArg));
  const b = flow ? await boardOf(flow) : null;
  if (!flow || !b) {
    console.log(`fix-first: no board configured: ${issue.dedupKey} not filed`);
    Deno.exit(0);
  }
  const ctx = await contextOf(b.board, flow, b.project, false);
  const open = (await b.board.issues(b.project)).map((i) => ({ ...i, open: !["done", "cancelled"].includes(ctx.roleAt(i.state) ?? "") }));
  if (alreadyFiled(open, issue.dedupKey)) {
    console.log(`fix-first: ${issue.dedupKey} is on the board already`);
    Deno.exit(0);
  }
  if (f.dry === "true") {
    console.log(`fix-first: would file "${issue.name}" (${issue.priority} ${issue.type})`);
    Deno.exit(0);
  }
  const priority = Object.entries(flow.priorities).find(([, v]) => v.plane === issue.priority)?.[0] ?? "P1";
  const r = await file(b.board, ctx, { title: issue.name, app, bug: true, priority, body: issue.body });
  console.log(`fix-first: ${r.key} filed in ${r.state}${r.module ? `, module ${r.module}` : ` (no module ${app})`}`);
} catch (e) {
  console.log(`fix-first: not filed (${(e as Error).message.split("\n")[0]})`);
  Deno.exit(1);
}
