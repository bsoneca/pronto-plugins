// The hourly pull request watch (PRs left with no session driving them): gh reads each watched repository's
// open pull requests, flow.js forgottenPrs says which nobody is driving, and the line is what `status` and
// `pronto-devflow prs` print.
import { cmd } from "../intents/shell.ts";
import { forgottenLine, forgottenPrs, prFactsOf, prMachine, prSince, prState } from "./flow.js";
import type { DevFlow } from "./spec.ts";

type Gh = (args: string[]) => Promise<{ ok: boolean; out: string; err: string }>;

/** A rollup entry as forgottenPrs reads it: a check run as it is (`startedAt`, `status` and `workflowName` say which run of the check it is and whether it still goes), a commit status (`context`, `state`) in a check's words. */
// deno-lint-ignore no-explicit-any
const checkOf = (c: any) => ({
  name: c.name ?? c.context,
  conclusion: c.conclusion ?? (["FAILURE", "ERROR"].includes(c.state) ? "FAILURE" : c.state),
  completedAt: c.completedAt ?? c.startedAt,
  startedAt: c.startedAt,
  status: c.status,
  workflowName: c.workflowName,
});

/** The open pull requests of `repos` as forgottenPrs reads them. A gh failure throws, naming the call. */
export async function openPrs(repos: string[], gh: Gh = (a) => cmd("gh", a)) {
  const prs = [];
  for (const repo of repos) {
    const list = await gh(["pr", "list", "--repo", repo, "--state", "open", "--limit", "100", "--json", "number,isDraft"]);
    if (!list.ok) throw new Error(`gh pr list ${repo}: ${list.err.trim().split("\n")[0]}`);
    for (const p of JSON.parse(list.out) as { number: number; isDraft: boolean }[]) {
      if (p.isDraft) continue;
      const v = await gh(["pr", "view", String(p.number), "--repo", repo, "--json", "statusCheckRollup,commits,comments,reviews"]);
      if (!v.ok) throw new Error(`gh pr view ${repo}#${p.number}: ${v.err.trim().split("\n")[0]}`);
      const d = JSON.parse(v.out);
      prs.push({ repo, number: p.number, isDraft: false, commits: d.commits ?? [], comments: d.comments ?? [], reviews: d.reviews ?? [], checks: (d.statusCheckRollup ?? []).map(checkOf) });
    }
  }
  return prs;
}

/** What the PR machine reads of a pull request: its head (8 hex digits and in full) and its facts. */
export type PrFacts = { head: string; headFull: string; updatedAt?: string; facts: Record<string, unknown>; since?: { at: string | null; by: string | null } };

/** The PR machine's facts for pull request `n` of `repo` (owner/name) as it is now (flow.js prFactsOf does the
 * reading): one `gh pr view` for the pull request and the checks, and `gh api --paginate` for every comment and, for the step facts, its files (`gh pr
 * view --json comments` is not read: a pull request that goes many Codex rounds has more comments than one page). The
 * check names are the flow's `prs.checks`. A gh failure throws, naming the call. */
export async function prFacts(repo: string, n: number, flow: DevFlow, now: Date = new Date(), gh: Gh = (a) => cmd("gh", a)): Promise<PrFacts> {
  const fields = "state,isDraft,mergeable,baseRefName,headRefOid,updatedAt,labels,author,files,changedFiles,isCrossRepository,statusCheckRollup,autoMergeRequest,commits,title";
  const v = await gh(["pr", "view", String(n), "--repo", repo, "--json", fields]);
  if (!v.ok) throw new Error(`gh pr view ${repo}#${n}: ${v.err.trim().split("\n")[0]}`);
  const jq = ".[] | {id, body, author: {login: .user.login}, authorAssociation: .author_association, createdAt: .created_at, updatedAt: .updated_at}";
  const c = await gh(["api", `repos/${repo}/issues/${n}/comments?per_page=100`, "--paginate", "--jq", jq]);
  if (!c.ok) throw new Error(`gh api ${repo}#${n} comments: ${c.err.trim().split("\n")[0]}`);
  const rest = c.out.split("\n").filter((l) => l.trim()).map((l) => JSON.parse(l));
  // The bot's Codex comments are edited in place each round: GraphQL keeps their earlier bodies (`userContentEdits`), the only record of the heads reviewed before. A failed read leaves `edits` out and `reviews` is read from the current bodies.
  const [o, name] = repo.split("/");
  const q = "query($o:String!,$r:String!,$n:Int!,$endCursor:String){repository(owner:$o,name:$r){pullRequest(number:$n){comments(first:50,after:$endCursor){pageInfo{hasNextPage endCursor} nodes{databaseId author{login} userContentEdits(first:100){nodes{diff}}}}}}}";
  const h = await gh(["api", "graphql", "--paginate", "-f", `query=${q}`, "-f", `o=${o}`, "-f", `r=${name}`, "-F", `n=${n}`, "--jq", '.data.repository.pullRequest.comments.nodes[] | select(.author.login == "github-actions") | {id: .databaseId, edits: [.userContentEdits.nodes[]?.diff]}']);
  const edits = new Map<number, string[]>();
  if (!h.ok) console.error(`gh api graphql ${repo}#${n} comment edits: ${h.err.trim().split("\n")[0] || "failed"}; reviews is read from the current comment bodies`);
  else {
    for (const l of h.out.split("\n").filter((x) => x.trim())) {
      try {
        const e = JSON.parse(l);
        edits.set(e.id, e.edits.filter((d: unknown) => typeof d === "string"));
      } catch { /* an unreadable line is no history */ }
    }
  }
  const comments = rest.map((x) => (edits.has(x.id) ? { ...x, edits: edits.get(x.id) } : x));
  // The diff for the step facts: one REST read of the pull request's files (patches included), no GraphQL.
  const d = await gh(["api", `repos/${repo}/pulls/${n}/files?per_page=100`, "--paginate", "--jq", ".[] | {filename, status, patch}"]);
  if (!d.ok) throw new Error(`gh api ${repo}#${n} files: ${d.err.trim().split("\n")[0]}`);
  const diff = d.out.split("\n").filter((l) => l.trim()).map((l) => JSON.parse(l));
  const view = JSON.parse(v.out);
  const pr = prFactsOf({ ...view, comments, diff }, { repo, key: flow.board.project.identifier, now: now.toISOString(), checks: flow.prs.checks, leadMerges: flow.prs.leadMerges.some((r) => r.toLowerCase() === repo.toLowerCase()) }) as PrFacts;
  const state = (prState(prMachine(), pr.facts) as { state: string }).state;
  return { ...pr, ...(typeof view.updatedAt === "string" ? { updatedAt: view.updatedAt } : {}), since: prSince(view, comments, state, pr.head, repo, flow.prs.checks) };
}

/** The lines `board.ts prstate` prints for a pull request: its state with head and round, what to do next (an
 * admin-merge with the full head it pins), and what a merge still misses. */
export function prLines(repo: string, n: number, pr: PrFacts) {
  const s = prState(prMachine(), pr.facts) as { state: string; says: string; steps: string[]; before: { says: string }[] };
  const round = pr.facts.round ? `, round ${pr.facts.round}` : "";
  const lines = [`${repo}#${n} ${s.state} (head ${pr.head}${round}): ${s.says}`];
  if (s.steps.length) lines.push(`  next: ${s.steps.join(" | ")}`);
  if (s.steps.some((x) => x === "admin-merge" || x === "admin-merge-yes")) lines.push(`  admin-merge: gh pr merge ${n} --repo ${repo} --squash --admin --match-head-commit ${pr.headFull}`);
  if (s.before.length) lines.push(`  before merge: ${s.before.map((b) => b.says).join("; ")}`);
  return lines;
}

/** The forgotten pull requests of the flow's `prs.repos`, and the line to print. */
export async function watchPrs(flow: DevFlow, now: Date, gh?: Gh) {
  const list = forgottenPrs(await openPrs(flow.prs.repos, gh), now, flow.prs.idleHours);
  return { list, line: forgottenLine(list) };
}
