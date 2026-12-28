// The dev flow's hooks: what GitHub, release-cron and pronto-flags tell the board.
//   hook.ts pr <repo> [--warn]                    a pull_request event (GITHUB_EVENT_PATH): its issue to Review, Merged, back to Implementing;
//                                                 a merge that added flags off where released files "Flip <flag> on in <app>" for each
//   hook.ts released <repo> <app> <commit>        release-cron confirmed <commit>: the app's Merged issues it holds go Live; and each flag on
//                                                 for everyone 7 days or more gets "Remove flag <flag> from <app>" in the Backlog, unless one
//                                                 is on the board already: aged from its Done flip issue (a title naming it, alone or with
//                                                 others), else from <commit>'s history of flags.json (release-cron runs it every release: no scheduler)
//                                                 Only while production still has the flag on, never one in the flow's flagsHeld or gone from flags.json or
//                                                 unknown to production's OFREP, and none for an app whose production cannot be read; each flag left out is said
//   hook.ts removals <repo> <app> [<commit>]      only the removal issues, by hand, as released at <commit> (HEAD by default)
//   hook.ts flipped <repo> <app> <flag...>        pronto-flags turned the flags on for everyone: their issues and flip issues are Done
//   hook.ts rolledback <repo> <app> <flag...>     a flip was rolled back: their Done issues go back to Live
// Only `pr` can fail (an issue key missing, rule 3; or the board unreadable after a bounded retry, `tell`: the job shows red and the merge is not held). The others say what they did and exit 0 whatever
// happens: a release or a flip never fails for the board.
import { cmd } from "../intents/shell.ts";
import { esc, type Issue } from "./board/board.ts";
import { addedFlags, backoff, breakerOpen, doneAt, fixReleased, flagNote, flagOf, flipIssueMove, flipIssueOf, flipTitle, keyOf, missingKey, moveFor, nameOf, prEvent, REMOVE_AFTER_DAYS, onSince, removalsDue, removeTitle, roleOf, unwaited, waitsRelease } from "./flow.js";
import { liveValue } from "./flags.ts";
import { removalsChecked } from "./removals.js";
import { type AppBoard, appBoardOf, type Gate, gated, gateOf } from "./released.ts";
import { boardOf, devflowOf, type DevFlow } from "./spec.ts";
import { callsDir, downUntil } from "./plane.ts";

type Conn = NonNullable<Awaited<ReturnType<typeof boardOf>>>;

async function stateIds(b: Conn) {
  const states = await b.board.states(b.project);
  const byName = new Map(states.map((s) => [s.name, s.id]));
  const byId = new Map(states.map((s) => [s.id, s.name]));
  return { id: (n: string) => byName.get(n) ?? "", name: (id: string) => byId.get(id) ?? "" };
}

/** What a retried `move` still owes: the target it planned and its comment, kept by the caller between tries so a move whose answer was lost
 * (or whose comment failed) is not lost with it: the next try finds the issue already there and writes the comment. */
export type Owed = { to: string; html: string; line: string; moved?: boolean };

/** Moves an issue for an event, with a comment saying why; what it did, as a line. `again` is kept by a caller that tries `move` again
 * (hook.ts `tell`): the plan is made once, and a later try only does what is not done. */
export async function move(b: Conn, issue: Issue, event: string, why: string, flow: DevFlow, modules?: string[], again?: { owed?: Owed }): Promise<string> {
  const s = await stateIds(b);
  // A kept plan is used only when the issue is already where it said: then only the comment is left. Anywhere else (the move did not happen,
  // or someone moved the issue meanwhile) it is planned again from the issue as it is now, and never written over what was done since.
  let owed = again?.owed && issue.state === s.id(again.owed.to) ? again.owed : undefined;
  // A plan that resumes may have written its comment already (the answer was lost): it is written only when the issue's comments do not hold it.
  if (owed) {
    owed.moved = true;
    const text = (h: string) => h.replace(/\s+/g, "");
    if ((await b.board.comments(b.project, issue.id)).some((c) => text(c.html).includes(text(owed!.html)))) return owed.line;
  }
  if (!owed) {
    const from = s.name(issue.state);
    // Where it ends: its flag's flip, or without a flag its release or merge (flow.js doneAt).
    const mods = modules ?? (await b.board.modulesByIssue(b.project)).get(issue.id) ?? [];
    // The rules reason in roles; the board knows the repository's names for its states.
    const role = moveFor(event, roleOf(flow.roles, from), doneAt(flagOf(issue.description_html), mods, [...flow.infra, ...flow.design]));
    const to = role ? nameOf(flow.roles, role) : null;
    const key = `#${issue.sequence_id}`;
    if (!to) {
      if (again) again.owed = undefined;
      return `${key} stays ${from} (${event})`;
    }
    owed = { to, html: `<p>${esc(from)} → ${esc(to)}: ${esc(why)}</p>`, line: `${key} ${from} → ${to}` };
    if (again) again.owed = owed;
    await b.board.moveIssue(b.project, issue.id, s.id(to));
    owed.moved = true;
  }
  await b.board.comment(b.project, issue.id, owed.html);
  return owed.line;
}

async function pr(warn: boolean, flow: DevFlow) {
  const ev = JSON.parse(await Deno.readTextFile(Deno.env.get("GITHUB_EVENT_PATH") ?? ""));
  const p = ev.pull_request;
  const labels: string[] = (p.labels ?? []).map((l: { name: string }) => l.name);
  const key = keyOf(flow.board.project.identifier, p.title, p.head?.ref);
  if (!key) {
    const m = missingKey(labels, flow.chore, warn, flow.board.project.identifier);
    console.log(m.say);
    Deno.exit(m.ok ? 0 : 1);
  }
  const event = prEvent(ev.action, !!p.merged);
  let b: Conn | null = null;
  const code = await finish(p.number, key, async () => {
    const got = await connect(key, flow, warn, realClock, STARTED + TRY_FOR_MS);
    if ("say" in got) return got;
    b = got.b;
    return await tell(b, key, p, event, ev.action, flow, warn, realClock, STARTED + TRY_FOR_MS);
  }, async () => {
    // Filing flip issues never fails the pull request's check: what went wrong is said, as the other hooks say it. It comes after the
    // move, whatever the move did, and has no retries of its own, so it cannot keep the move from being written or said.
    if (b && event === "merged") await fileFlips(p, ev.repository?.full_name ?? "", b, flow).catch((e) => console.log(`devflow: WARNING: no flip issues filed: ${(e as Error).message.split("\n")[0]}`));
  }, STARTED + DEADLINE_MS - Date.now());
  // Always: what is still pending (a flip step that hangs, a gh child) must not keep the job alive past its deadline.
  Deno.exit(code);
}

/** When this process started: the retry window and the deadline run from it. */
const STARTED = Date.now();

/** The whole hook ends by this long after it started (a job is killed at 10 minutes, with no word): what is still running then is left, and the
 * `::error::` line is said. The retry window (TRY_FOR_MS) ends well before it, so the deadline only meets a call that hangs or the flip issues (HOOK_DEADLINE_MS and HOOK_TRY_MS shorten the two, for the cases). */
export const DEADLINE_MS = Number(Deno.env.get("HOOK_DEADLINE_MS") ?? "") || 8 * 60_000;

/** Runs the board step, says what it says, then the flip step, and gives the job's exit; both are raced against `ms`, so the line that
 * tells a lost move to someone is always printed: `::error::` when the move was not told in time, a warning when only the flip issues
 * were not filed (the move's own exit stands). `say` prints. */
export async function finish(prNumber: number, key: string, step: () => Promise<{ say: string; code: number }>, flips: () => Promise<void>, ms: number, say: (l: string) => void = console.log): Promise<number> {
  let told: { say: string; code: number } | null = null;
  const work = (async () => {
    told = await step();
    say(told.say);
    await flips();
    return told.code;
  })();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const late = new Promise<number>((ok) => {
    timer = setTimeout(() => {
      if (told) say(`::warning::${key}: the flip issues of pull request #${prNumber} were not all filed in time`);
      else say(`::error::${key}: the board did not answer in ${Math.round(DEADLINE_MS / 60000)} minutes, so its issue was not moved: re-run this job`);
      ok((told as { code: number } | null)?.code ?? 1);
    }, Math.max(0, ms));
  });
  try {
    return await Promise.race([work, late]);
  } finally {
    clearTimeout(timer);
  }
}

/** The board's own words for a thing that is not there: Plane's JSON 404 for a missing issue (read from the real board:
 * `{"error": "The requested resource does not exist."}`, or the framework's `{"detail": "Not found."}`). Another JSON error is not: an unknown
 * route answers `{"error": "Page not found."}`, a wrong address; nor is a proxy's page, a body cut at 300 characters (plane.ts), or any other
 * failure. plane.ts puts the status and the body in its message (`plane GET <path>: 404 <body>`, then ` (retry budget of N spent)` when it was),
 * which is all this reads: plane.ts is baked into the factory controller's image and is left as it is, so a change of that message fails the
 * cases that run the real Plane class (tests/unit/devflow_hook.cue). Only a read of an issue (`/workspaces/<w>/issues/<KEY>/`) counts. */
function planeMissing(m: string): boolean {
  const body = /^plane GET \/workspaces\/[^/\s]+\/issues\/[\w-]+\/: 404 ([\s\S]*?)(?: \(retry budget of \d+ spent\))?$/.exec(m)?.[1];
  if (!body) return false;
  try {
    const j = JSON.parse(body);
    return j?.error === "The requested resource does not exist." || j?.detail === "Not found.";
  } catch {
    return false;
  }
}

/** Whether a failure of the board says the issue is not there, and not that the board could not be read: Plane's own 404 (planeMissing), or the
 * GitHub board's, which says it in its GraphQL error ("Could not resolve to an Issue with the number of N") or in its own words ("no issue #N"). */
export function isMissing(e: unknown): boolean {
  const m = (e as Error)?.message ?? "";
  return planeMissing(m) || /: no issue #\d+ in /.test(m) || /Could not resolve to an Issue with the number of \d+/.test(m);
}

/** Whether a failure of `boardOf` is its whole message for a board that answered and has no such project (spec.ts), which no retry changes. */
const noProject = (e: unknown, flow: DevFlow) => (e as Error)?.message === `no project ${flow.board.project.identifier} in ${flow.board.workspace}: run bin/pronto connect plane`;

/** A reason as a workflow command's message: `%`, CR and LF are escaped, or the annotation would end early or swallow what follows. */
export const annotated = (s: string) => s.replaceAll("%", "%25").replaceAll("\r", "%0D").replaceAll("\n", "%0A");

/** How long a hook tries a failing board again, from the start of the process: well inside a job's 10 minutes, since one more call may still
 * take its own 30 s timeouts (plane.ts) after this ends. */
export const TRY_FOR_MS = Number(Deno.env.get("HOOK_TRY_MS") ?? "") || 150_000;

/** What `tryAgain` reads from the world: the clock, the wait, the shared breaker's `down-until` (plane.ts) and where a try is said. */
export type Clock = { now: () => number; sleep: (ms: number) => Promise<void>; until: () => Promise<number | null>; say: (line: string) => void; open: (url: string) => Promise<boolean> };
export const realClock: Clock = { now: Date.now, sleep: (ms) => new Promise((ok) => setTimeout(ok, ms)), until: () => downUntil(callsDir()), say: (l) => console.log(l),
  // Whether a pull request is open, through gh; a read that fails throws (`tell` says it and goes on).
  open: async (url) => {
    const r = await cmd("gh", ["pr", "view", url, "--json", "state", "-q", ".state"]);
    if (!r.ok) throw new Error(`gh pr view ${url}: ${r.err.trim().split("\n")[0]}`);
    return r.out.trim() === "OPEN";
  },
};

/** A failure `tryAgain` does not try again. */
class Final extends Error {
  constructor(e: unknown) {
    super((e as Error).message);
  }
}

/** Runs `op` until it works. A `Final` failure (the issue is not there) is thrown at once; any other is said with its
 * reason and tried again after flow.js `backoff`, or, while the shared breaker is open, when it closes (a call made before then fails
 * without asking Plane). It gives up, with the last failure, when the next wait would end after `end` (a time). */
export async function tryAgain<T>(what: string, op: () => Promise<T>, c: Clock, end: number): Promise<T> {
  for (let attempt = 0;; attempt++) {
    try {
      return await op();
    } catch (e) {
      if (e instanceof Final) throw e;
      const open = await c.until();
      const wait = open !== null && breakerOpen(open, c.now()) ? open - c.now() + 1000 : backoff(attempt);
      const why = (e as Error).message.split("\n")[0];
      if (c.now() + wait > end) {
        c.say(`devflow: ${what} failed (try ${attempt + 1}): ${why}; no time left to try again`);
        throw e;
      }
      c.say(`devflow: ${what} failed (try ${attempt + 1}): ${why}; trying again in ${Math.ceil(wait / 1000)} s`);
      await c.sleep(wait);
    }
  }
}

/** The signed-in board, its projects read with the same retries as `tell`. `{b}` when it is there; else what to say and the job's exit:
 * only no token is not a failure (exit 0 under `warn`); a project missing on a board that answered, or a board that never answered, is one
 * (`::error::`, exit 1 even under `warn`, the first at once). `open` is boardOf. */
export async function connect(key: string, flow: DevFlow, warn: boolean, c: Clock = realClock, end = c.now() + TRY_FOR_MS, open: typeof boardOf = boardOf): Promise<{ b: Conn } | { say: string; code: number }> {
  try {
    const b = await tryAgain(`${key}'s board read`, () => open(flow).catch((e) => { throw noProject(e, flow) ? new Final(e) : e; }), c, end);
    if (b) return { b };
    return { say: `${key}: the board is not reachable yet (no PLANE_TOKEN): not told`, code: warn ? 0 : 1 };
  } catch (e) {
    // With a token, a project that is not there is a wrong setup or a token that lost its access: every merge would be lost silently, so it is red, at once.
    if (e instanceof Final) return { say: `::error::${annotated(`${key}: ${(e as Error).message}; its issue was not moved`)}`, code: 1 };
    return { say: `::error::${annotated(`${key}: the board could not be read (${(e as Error).message.split("\n")[0]}); its issue was not moved: re-run this job`)}`, code: 1 };
  }
}

/** Tells the board of a pull request's event: the issue read, the pull request linked, the issue moved, the whole of it tried again
 * (each step is the same twice: a link is added once, a move to where the issue is already stays). `say` is what to print and `code`
 * the job's exit: 0; 1 when the board could not be read or written even after the retries, so the job shows red and someone
 * re-runs it (automerge waits for ci and the gate, not for this job, so the merge is not held); an issue that is not on the board
 * (a 404) is only warned about with `warn`, as a missing key is. A `closed` event first looks for another linked pull request that is open (the
 * issue then stays in Review); that read needs a job that can read pull requests, which pronto's board job cannot yet (PRONTO-4248, its token has
 * `contents: read` only), so there it says the pull request could not be read and moves the issue as it always did. */
export async function tell(b: Conn, key: string, p: { number: number; title: string; html_url: string; closed_at?: string | null }, event: ReturnType<typeof prEvent>, action: string, flow: DevFlow, warn: boolean, c: Clock = realClock, end = c.now() + TRY_FOR_MS): Promise<{ say: string; code: number }> {
  const again: { owed?: Owed } = {};
  // Each other pull request is asked of gh once, outside the board's retries (a retry of the board never asks again). One gh cannot read
  // (the job's token reads no pull request in a private repository: PRONTO-4248) is said and answers null: then the board's own history decides
  // (below), and without it the move is made as it was before this check.
  const asked = new Map<string, boolean | null>();
  const opened = async (url: string) => {
    if (!asked.has(url)) {
      asked.set(url, await c.open(url).catch((e) => (c.say(`devflow: WARNING: ${url} could not be read (${(e as Error).message.split("\n")[0]}): taken as not open unless the issue entered Review after #${p.number} closed`), null)));
    }
    return asked.get(url)!;
  };
  try {
    const say = await tryAgain(`${key}'s board update`, async () => {
      // Only the issue's own read says "not there": a 404 of a later call is a failure like any other.
      const issue = await b.board.issue(key).catch((e) => { throw isMissing(e) ? new Final(e) : e; });
      const links = await b.board.links(b.project, issue.id);
      if (!links.some((l) => l.url === p.html_url)) await b.board.link(b.project, issue.id, p.html_url, `#${p.number} ${p.title}`);
      // A closed event leaves the issue in Review while another of its pull requests is open (a retry after #6 opened must not send it back under it),
      // unless the plan is already done and only its comment is left.
      if (event === "closed" && !(again.owed && issue.state === (await stateIds(b)).id(again.owed.to))) {
        let unread: string | null = null;
        for (const l of links.filter((l) => /\/pull\/\d+$/.test(l.url) && l.url !== p.html_url)) {
          const o = await opened(l.url);
          if (o) return `${key}: stays (closed #${p.number}, ${l.url} is open)`;
          if (o === null) unread ??= l.url;
        }
        // A pull request that cannot be read may have put the issue back in Review after this one closed (a retry runs late): the history says it.
        const review = (await stateIds(b)).id(nameOf(flow.roles, "review"));
        if (unread && p.closed_at && issue.state === review && b.board.stateMoves) {
          const closed = Date.parse(p.closed_at);
          if ((await b.board.stateMoves(b.project, issue.id)).some((m) => m.to === review && Date.parse(m.at) > closed)) {
            return `${key}: stays (closed #${p.number}; it entered Review after that, and ${unread} could not be read)`;
          }
        }
      }
      return event ? await move(b, issue, event, `pull request #${p.number} ${event}`, flow, undefined, again) : `${key}: nothing to do for ${action}`;
    }, c, end);
    return { say, code: 0 };
  } catch (e) {
    if (e instanceof Final) return { say: `${key} is not on the board`, code: warn ? 0 : 1 };
    // What is true of the move, from the plan: not made (no plan), made but its comment not written, or made or not (its answer lost).
    const moved = !again.owed ? "its issue was not moved" : again.owed.moved ? `its issue was moved (${again.owed.line}) but the comment saying why was not written` : "its issue may not have been moved";
    return { say: `::error::${annotated(`${key}: the board could not be told about pull request #${p.number} (${(e as Error).message.split("\n")[0]}); ${moved}: re-run this job`)}`, code: 1 };
  }
}

/** A file of the repository at a commit, through GitHub's API (the hook's checkout has only devflow/):
 * null when it is not there. */
async function fileAt(repo: string, path: string, ref: string): Promise<string | null> {
  const r = await cmd("gh", ["api", "-H", "Accept: application/vnd.github.raw", `repos/${repo}/contents/${path}?ref=${ref}`]);
  if (r.ok) return r.out;
  if (/HTTP 404/.test(r.err)) return null;
  throw new Error(`gh api ${path}@${ref.slice(0, 8)}: ${r.err.trim().split("\n")[0]}`);
}

/** Every flag a merged pull request added that is off where its app is released gets a flip issue in
 * the Backlog (PRONTO-265: "When there are flags to be flipped, create a new issue."): "Flip <flag> on
 * in <app>", in the app's module, with the flag's note, its Flag line and the pull request linked. A
 * flip issue already on the board for that flag and app, in any state, is reused. */
async function fileFlips(p: { number: number; html_url: string; title: string; base: { sha: string }; merge_commit_sha: string }, repo: string, b: Conn, flow: DevFlow) {
  const files = await cmd("gh", ["api", "--paginate", `repos/${repo}/pulls/${p.number}/files`, "-q", ".[].filename"]);
  if (!files.ok) throw new Error(`gh api pulls/${p.number}/files: ${files.err.trim().split("\n")[0]}`);
  const apps = [...new Set(files.out.split("\n").map((f) => /^apps\/([^/]+)\/flags\/flags\.json$/.exec(f.trim())?.[1]).filter((a): a is string => !!a))];
  if (!apps.length) return;
  const s = await stateIds(b);
  const modules = await b.board.modulesByIssue(b.project);
  const issues = (await b.board.issues(b.project)).map((i) => ({ ...i, modules: modules.get(i.id) ?? [] }));
  const mods = await b.board.modules(b.project);
  for (const app of apps) {
    const path = `apps/${app}/flags/flags.json`;
    const base = await fileAt(repo, path, p.base.sha);
    const head = await fileAt(repo, path, p.merge_commit_sha);
    const added = addedFlags(base ? JSON.parse(base) : null, head ? JSON.parse(head) : null);
    if (!added.length) continue;
    const spec = (await fileAt(repo, `apps/${app}/flags_spec.cue`, p.merge_commit_sha)) ?? "";
    for (const flag of added) {
      const had = flipIssueOf(issues, flag, app);
      if (had) {
        if (!(await b.board.links(b.project, had.id)).some((l) => l.url === p.html_url)) await b.board.link(b.project, had.id, p.html_url, `#${p.number} ${p.title}`);
        console.log(`${flag}: #${had.sequence_id} is its flip issue already`);
        continue;
      }
      const note = flagNote(spec, flag) ?? `(no note for ${flag} in apps/${app}/flags_spec.cue)`;
      const body = `<p>Flag \`${esc(flag)}\` merged off where ${esc(app)} is released, in #${p.number} ${esc(p.title)}. What it does: ${esc(note)}</p>` +
        `<p>Done when: \`pronto-flags push --flip ${esc(flag)}\` (where the repo pins pronto-flags: its pinned entry point, in pronto tools/flags/pronto-flags) turned it on for everyone and its production cases passed; or the owner says it stays off and the flag is retired. A flip changes what players see, so it waits for the owner's go.</p>` +
        `<p>Flag: ${esc(flag)}</p>`;
      const made = await b.board.createIssue(b.project, { name: flipTitle(flag, app), description_html: body, priority: "none", state: s.id(nameOf(flow.roles, "backlog")), labels: [] });
      const mod = mods.find((m) => m.name === app);
      if (mod) await b.board.addToModule(b.project, mod.id, [made.id]);
      await b.board.link(b.project, made.id, p.html_url, `#${p.number} ${p.title}`);
      issues.push({ ...made, modules: mod ? [app] : [] });
      console.log(`${flag}: filed #${made.sequence_id} ${flipTitle(flag, app)}`);
    }
  }
}

/** The board's issues in these states, with what the dev flow reads of each. */
async function inStates(b: Conn, names: string[]) {
  const s = await stateIds(b);
  const want = new Set(names.map(s.id));
  const modules = await b.board.modulesByIssue(b.project);
  return (await b.board.issues(b.project)).filter((i) => want.has(i.state)).map((i) => ({ issue: i, modules: modules.get(i.id) ?? [] }));
}

/** Whether an issue is the app's: it is in the app's module, or in none. */
const forApp = (modules: string[], app: string) => modules.length === 0 || modules.includes(app);

type AppIssue = AppBoard["issues"][number];

/** One release told to the board: the app and the commit in the checkout `repo`, the board behind the hook's gate, its states and
 * the app's issues, read once. */
interface Run {
  repo: string;
  app: string;
  commit: string;
  flow: DevFlow;
  b: Conn;
  gate: Gate;
  s: Awaited<ReturnType<typeof stateIds>>;
  board: AppBoard;
}

export async function runOf(repo: string, app: string, commit: string, conn: Conn, flow: DevFlow): Promise<Run> {
  const gate = gateOf();
  const b = { ...conn, board: gated(conn.board, gate) };
  // "plugins" as in flow.js doneAt: with the infra and design modules, what decides where a flagless issue ends.
  const [s, board] = await Promise.all([stateIds(b), appBoardOf(b, app, [...flow.infra, ...flow.design, "plugins"])]);
  return { repo, app, commit, flow, b, gate, s, board };
}

const pullsIn = (links: { url: string }[]) => links.map((l) => l.url).filter((u) => /\/pull\/\d+$/.test(u));

/** An issue's linked pull requests, each `{url, merged, held}`: merged when gh gives it a merge commit, held
 * when that commit is in the released one. */
async function prsOf({ repo, commit, b, gate }: Run, issue: Issue) {
  const out: { url: string; read: boolean; merged: boolean; held: boolean }[] = [];
  for (const url of pullsIn(await b.board.links(b.project, issue.id))) {
    const v = await gate(() => cmd("gh", ["pr", "view", url, "--json", "mergeCommit", "-q", ".mergeCommit.oid"]));
    const sha = v.out.trim();
    const merged = v.ok && !!sha;
    out.push({ url, read: v.ok, merged, held: merged && (await cmd("git", ["merge-base", "--is-ancestor", sha, commit], { cwd: repo })).ok });
  }
  return out;
}

/** The issue read again just before it is written, with its comments; throws when anything its move was decided from is no
 * longer what was read: its state, title, labels, flag, modules or linked pull requests. The next release decides it anew. The issue
 * itself is read last, since a state is what changes most; a change in the moment before the write is still written over (Plane
 * has no write that only holds for an unchanged issue). */
async function readAgain({ b, flow, board }: Run, { issue, modules }: AppIssue, prs: { url: string }[]) {
  const flag = flagOf(issue.description_html);
  const [links, comments, mods] = await Promise.all([b.board.links(b.project, issue.id), b.board.comments(b.project, issue.id), board.modulesNow(issue.id, !flag)]);
  const now = await b.board.issue(`${flow.board.project.identifier}-${issue.sequence_id}`);
  const same = (x: string[] = [], y: string[] = []) => x.length === y.length && x.every((v) => y.includes(v));
  const changed = Object.entries({
    state: now.state === issue.state,
    title: now.name === issue.name,
    labels: same(now.labels, issue.labels),
    flag: flagOf(now.description_html) === flag,
    // With a flag only the app's own module counts (flow.js doneAt).
    modules: flag ? mods.length > 0 : same(mods, modules),
    "pull requests": same(pullsIn(links), prs.map((p) => p.url)),
  }).filter(([, kept]) => !kept).map(([what]) => what);
  if (changed.length) throw new Error(`its ${changed.join(" and ")} changed while the board was read`);
  return { now, comments };
}

/** Whether a run that was stopped before its write left its comment: one that starts so (up to the space after the app's name; the commit may differ), made since
 * the issue came to the state it is in. A board that cannot say when that was answers no. */
async function said({ b }: Run, issue: Issue, comments: { html: string; at: string }[], start: string): Promise<boolean> {
  const text = (h: string) => h.replace(/\s+/g, " ");
  const mine = comments.filter((c) => text(c.html).includes(text(`<p>${start}`)));
  if (!mine.length || !b.board.stateMoves) return false;
  const since = Math.max(0, ...(await b.board.stateMoves(b.project, issue.id)).filter((m) => m.to === issue.state).map((m) => Date.parse(m.at)));
  return mine.some((c) => Date.parse(c.at) > since);
}

/** Tells the board of a release: every read that decides a move comes before the first write, so a board half read moves nothing.
 * Each step writes last what a later run looks for, so a run stopped anywhere is finished by the next one, with nothing written twice. */
export async function tellReleased(repo: string, app: string, commit: string, conn: Conn, flow: DevFlow, now = new Date()) {
  const run = await runOf(repo, app, commit, conn, flow);
  await released(run, now);
  // Freeing waiting flips never costs the release's other hooks (fileRemovals).
  await freeWaiting(run).catch((e) => console.log(`devflow: WARNING: waiting flips not checked: ${(e as Error).message}`));
  await fileRemovals(run, now);
}

async function released(run: Run, now: Date) {
  const { app, commit, b, flow, s, board } = run;
  const to = ({ issue, modules }: AppIssue) => moveFor("released", roleOf(flow.roles, s.name(issue.state)), doneAt(flagOf(issue.description_html), modules, [...flow.infra, ...flow.design]));
  // Merged, or Live and waiting only for a release that finishes it: a flagless bug fix (a flagged one waits for its flip).
  const due = await Promise.all(board.issues.filter(to).map(async (i) => ({ ...i, prs: await prsOf(run, i.issue) })));
  for (const { issue, modules, prs } of due) {
    // The pull request that merged it: its merge commit is in what was released, or it waits.
    if (!prs.some((p) => p.held)) continue;
    const from = s.name(issue.state);
    const next = nameOf(flow.roles, to({ issue, modules })!);
    const start = `${esc(from)} → ${esc(next)}: ${esc(app)} released `;
    // An issue that cannot be read again, or whose history cannot, waits for the next release and does not stop the others.
    const told = await readAgain(run, { issue, modules }, prs).then((again) => said(run, issue, again.comments, start))
      .catch((e) => (console.log(`devflow: WARNING: #${issue.sequence_id} not moved: ${(e as Error).message.split("\n")[0]}`), null));
    if (told === null) continue;
    if (!told) await b.board.comment(b.project, issue.id, `<p>${start}${esc(commit.slice(0, 8))}</p>`);
    await b.board.moveIssue(b.project, issue.id, s.id(next));
    // What fileRemovals reads of it, as the board has it now.
    Object.assign(issue, { state: s.id(next), completed_at: now.toISOString() });
    console.log(`#${issue.sequence_id} ${from} → ${next}`);
  }
}

/** An Implementing flip issue waiting for a release (PRONTO-666) whose fix this release holds loses its
 * label, so it holds a slot again and the flip can run (flow.js fixReleased). */
async function freeWaiting(run: Run) {
  const { app, commit, b, flow, s, board } = run;
  const waitId = (await b.board.labels(b.project)).find((l) => l.name === flow.waitLabel)?.id ?? null;
  if (!waitId) return;
  for (const { issue, modules } of board.issues) {
    if (issue.state !== s.id(flow.roles.implementing) || !waitsRelease("implementing", issue.name, issue.labels, waitId)) continue;
    // One issue's failure (gh, the board) leaves its label and does not stop the others.
    try {
      const prs = await prsOf(run, issue);
      if (prs.some((p) => !p.read)) console.log(`devflow: WARNING: #${issue.sequence_id}: a linked pull request could not be read, so it still waits`);
      if (!fixReleased(prs)) continue;
      if (!b.board.setLabels) throw new Error("this board cannot set an issue's labels");
      const fixes = prs.filter((p) => p.merged).map((p) => `#${/\d+$/.exec(p.url)![0]}`).join(", ");
      const start = `${esc(fixes)} released in ${esc(app)} `;
      const again = await readAgain(run, { issue, modules }, prs);
      if (!(await said(run, issue, again.comments, start))) await b.board.comment(b.project, issue.id, `<p>${start}${esc(commit.slice(0, 8))}: the flip can run</p>`);
      await b.board.setLabels(b.project, issue.id, unwaited(again.now.labels, waitId));
      console.log(`#${issue.sequence_id} no longer waits for a release (${fixes} released)`);
    } catch (e) {
      console.log(`devflow: WARNING: #${issue.sequence_id} still waits for a release: ${(e as Error).message}`);
    }
  }
}

/** The app's flags.json at each commit that changed it along `commit`'s first-parent history in the
 * checkout `repo`, newest first, `{at, flags}` (flow.js onSince): none when it is not a checkout. */
async function flagVersions(repo: string, app: string, commit: string) {
  const path = `apps/${app}/flags/flags.json`;
  const log = await cmd("git", ["log", "--first-parent", "--format=%H %cI", commit, "--", path], { cwd: repo });
  if (!log.ok) throw new Error(`git log ${path}: ${log.err.trim().split("\n")[0]}`);
  const versions: { at: string; flags: unknown }[] = [];
  for (const line of log.out.trim().split("\n").filter(Boolean)) {
    const [sha, at] = line.split(" ");
    const file = await cmd("git", ["show", `${sha}:${path}`], { cwd: repo });
    // A version that deleted the file ends the history: nothing was on across it.
    if (!file.ok) break;
    versions.push({ at, flags: JSON.parse(file.out) });
  }
  return versions;
}

/** What production answers for each of `flags` of the app (its OFREP, with flags.ts's own read and its 15 s limit), `{flag: value|null}`,
 * asked together, as many at once as the hook's gate lets; null when production could not be read (no address in the
 * app's flags_spec.cue, or any request failed or timed out), said. Never throws. */
async function liveOf({ repo, app, gate }: Run, flags: string[]): Promise<Record<string, unknown> | null> {
  if (!flags.length) return {};
  try {
    const spec = await Deno.readTextFile(`${repo}/apps/${app}/flags_spec.cue`);
    const url = /^flagsLive:\s*url:\s*"([^"]+)"/m.exec(spec)?.[1];
    if (!url) throw new Error(`no flagsLive url in apps/${app}/flags_spec.cue`);
    return Object.fromEntries(await Promise.all(flags.map(async (f) => [f, await gate(() => liveValue(url, f))] as const)));
  } catch (e) {
    console.log(`devflow: WARNING: production's flags were not read, so no removal issues for ${app} this run: ${(e as Error).message.split("\n")[0]}`);
    return null;
  }
}

/** A flag on for everyone for 7 days gets one Backlog issue, "Remove flag <flag> from <app>", in the app's module:
 * done means the flag and its off-path code are deleted from the app and shipped through release-cron. A flag
 * with a Done flip issue (its title names it, alone or with others) counts from the board's completion time
 * (updated_at when it has none) and links the flip issue; one on by default with no Done flip issue counts from
 * the released history of the app's flags.json (`commit` in the checkout `repo`). A removal issue already on the
 * board, in any state, is reused, so a run files only what is missing: the app's module is asked first, then the whole project for its exact title,
 * since a run stopped after it made one left it in no module, and that one is only finished. A search that fails files nothing. A held flag, one gone from the newest flags.json, one production has off or
 * not true, and one its OFREP does not know (a server flag) are left out, said (removals.js). `now` is injected. */
export async function fileRemovals(run: Run, now = new Date()) {
  const { repo, app, commit, b, flow, s, board } = run;
  const issues = board.issues.map(({ issue, modules }) => ({ ...issue, state: roleOf(flow.roles, s.name(issue.state)) as string, modules, doneAt: issue.completed_at ?? issue.updated_at ?? "" }));
  // Without the history (no checkout), only the flip issues count: said, never failing the run.
  const versions = await flagVersions(repo, app, commit).catch((e) => (console.log(`devflow: WARNING: no flags.json history, so only flip issues count: ${(e as Error).message}`), []));
  const on = onSince(versions);
  // The flags the newest flags.json still has (null: no history read, so none is judged removed).
  const present = versions.length ? Object.keys((versions[0].flags as { flags?: object })?.flags ?? {}) : null;
  const { host, workspace, project } = flow.board;
  const dues = removalsDue(issues, app, now, REMOVE_AFTER_DAYS, on);
  const held = new Set(flow.flagsHeld.filter((h) => h.app === app).map((h) => h.flag));
  const live = await liveOf(run, dues.map((d) => d.flag).filter((f) => !held.has(f) && (!present || present.includes(f))));
  const { file, left } = removalsChecked(dues, app, flow.flagsHeld, live, present);
  for (const l of left) console.log(`${l.flag}: removal left out (${l.why})`);
  const found = await Promise.all(file.map((d) => board.titled(removeTitle(d.flag, app)))).catch((e) => {
    console.log(`devflow: WARNING: the board could not be searched, so no removal issues for ${app} this run: ${(e as Error).message.split("\n")[0]}`);
    return null;
  });
  if (!found) return;
  for (const [x, due] of file.entries()) {
    const { flag } = due;
    const had = found[x];
    const key = "flip" in due ? `${project.identifier}-${due.flip.sequence_id}` : "";
    const since = "flip" in due
      ? `since its flip ${esc(key)} went Done (${esc(due.flip.doneAt)})`
      : `since ${esc(due.since)}, when apps/${esc(app)}/flags/flags.json turned it on by default (it has no Done flip issue)`;
    const body = `<p>Flag \`${esc(flag)}\` has been on for everyone in ${esc(app)} for ${REMOVE_AFTER_DAYS} days or more, ${since}.</p>` +
      `<p>Done when: the flag and its off-path code are deleted from ${esc(app)} (\`flags_spec.cue\`, \`flags/flags.json\`, the code, the scenarios) and that is shipped through release-cron.</p>` +
      `<p>Flag: ${esc(flag)}</p>`;
    const made = had ?? await b.board.createIssue(b.project, { name: removeTitle(flag, app), description_html: body, priority: "none", state: s.id(nameOf(flow.roles, "backlog")), labels: [] });
    const flip = `https://${host}/${workspace}/browse/${key}/`;
    if ("flip" in due && !(had && (await b.board.links(b.project, had.id)).some((l) => l.url === flip))) await b.board.link(b.project, made.id, flip, `${key} ${due.flip.name}`);
    // Last: from here on a run finds it in the module and has nothing left to do.
    if (board.module) await b.board.addToModule(b.project, board.module.id, [made.id]);
    console.log(`${flag}: ${had ? "found" : "filed"} #${made.sequence_id} ${removeTitle(flag, app)} (${"flip" in due ? `flip ${key} Done ${due.flip.doneAt}` : `on since ${due.since}`})`);
  }
}

async function flip(event: "flipped" | "rolledback", app: string, flags: string[], b: Conn, flow: DevFlow) {
  const from = event === "flipped" ? [flow.roles.merged, flow.roles.live] : [flow.roles.done];
  for (const { issue, modules } of await inStates(b, from)) {
    const flag = flagOf(issue.description_html);
    if (!flag || !flags.includes(flag) || !forApp(modules, app)) continue;
    console.log(await move(b, issue, event, event === "flipped" ? `${flag} is on for everyone in ${app}` : `${flag}'s flip in ${app} was rolled back`, flow, modules));
  }
  if (event !== "flipped") return;
  // Each flag's flip issue (fileFlips, or filed by hand) is Done from wherever it waits.
  const s = await stateIds(b);
  const modules = await b.board.modulesByIssue(b.project);
  const issues = (await b.board.issues(b.project)).map((i) => ({ ...i, modules: modules.get(i.id) ?? [] }));
  for (const flag of flags) {
    const issue = flipIssueOf(issues, flag, app);
    if (!issue) continue;
    const from = s.name(issue.state);
    const role = flipIssueMove(roleOf(flow.roles, from));
    if (!role) { console.log(`#${issue.sequence_id} stays ${from} (flipped)`); continue; }
    const to = nameOf(flow.roles, role);
    await b.board.moveIssue(b.project, issue.id, s.id(to));
    await b.board.comment(b.project, issue.id, `<p>${esc(from)} → ${esc(to)}: ${esc(`${flag} is on for everyone in ${app}`)}</p>`);
    console.log(`#${issue.sequence_id} ${from} → ${to}`);
  }
}

if (import.meta.main) {
  const [verb, repoArg, ...rest] = Deno.args;
  const repo = repoArg ? await Deno.realPath(repoArg) : "";
  const flow = repo ? await devflowOf(repo) : null;
  if (!verb || !repo) {
    console.error("usage: hook.ts pr|released|removals|flipped|rolledback <repo> ...");
    Deno.exit(2);
  }
  if (!flow) {
    console.log(`devflow: ${repo} has no devflow/devflow.cue: nothing to tell`);
    Deno.exit(0);
  }
  if (verb === "pr") {
    await pr(rest.includes("--warn"), flow);
  } else {
    try {
      const b = await boardOf(flow);
      if (!b) {
        console.log("devflow: no board token (PLANE_TOKEN or Secret Manager): the board was not told");
      } else if (verb === "released") {
        await tellReleased(repo, rest[0], rest[1], b, flow);
      } else if (verb === "removals") {
        await fileRemovals(await runOf(repo, rest[0], rest[1] ?? "HEAD", b, flow));
      } else if (verb === "flipped" || verb === "rolledback") {
        await flip(verb, rest[0], rest.slice(1), b, flow);
      } else {
        console.error(`devflow: no hook ${verb}`);
        Deno.exit(2);
      }
    } catch (e) {
      console.log(`devflow: WARNING: the board was not told: ${(e as Error).message.split("\n")[0]}`);
    }
  }
}
