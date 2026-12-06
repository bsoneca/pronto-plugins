// The board as the skills use it (skills/pronto-sprint-plan, pronto-issue, pronto-bug): each verb one
// step of the flow, its rule decided in flow.js and its queue logic in queue.ts, so a session never
// moves an issue by hand. There are no sprints (PRONTO-658): Ready is a queue, pulled in the flow's queue.order (ready: first in first out; filed: oldest filed first),
// and a bug at a queue.jump priority (P1 or P0) jumps it.
//   board.ts status <repo> [--json]                     the slots busy, what is stuck, each lane's Ready queue with ages, what starves, merges by day (from each issue's completed_at; today's from its history), the open issues by state
//   board.ts start <repo> <KEY> [--session <id>]        Implementing, if its lane (engineer, SRE or architect) has a slot (a P0 always); the claim comment names the session (else env PRONTO_SESSION), so status shows who holds the key
//   board.ts pull <repo> [--lane engineer|SRE|architect|feature] [--session <id>]  start the lane's first issue in the Ready queue (feature: an engineer's feature issue alone; the engineer lane's reserved slots take only those)
//   board.ts flow <repo> [--days N] [--json] [--html <file>] [--from <snapshot.json>] [--dora <file>] [--runs <dir>]   how the flow ran over the last N days (7), against the N before: the verdict first (devflow/flow.js flowVerdict), then lead time, throughput, flow efficiency and each stage's time, work or wait, from the issues completed in the window (the summary line is kept for status), then the lead time from Ready split into Ready wait, work, PR states, release gap and release run, the bottlenecks (every state of the three machines ranked by its share of that lead time, waits apart from work: workflow.cue and workflow_pr.cue say which is which), the pull requests (time in each state, Codex rounds, red and its fix), the releases (outcomes by cause, time per step and state, from release-cron's runs.jsonl, --runs <dir> reads another state directory), the lanes' throughput and WIP, and this window against the last (`too few to compare` below 7 on either side), all computed from the event log (devflow/stats.cue); a source that cannot be read (the board, gh, runs.jsonl) is named, the rest is shown and the exit is 1. --json prints the snapshot (stats.cue #FlowSnapshot: titles and comments are never in it); --html writes the page from it (devflow/render.js flowHtml, in BRT, as one self-contained page); --html <file> --from <snapshot.json> renders a saved snapshot with no read at all (--from needs --html, else exit 2); --dora <file> sets a saved `tools/metrics/dashboard.ts --json-out` beside the lead time (three figures an app, nothing else of it)
//   board.ts move <repo> <KEY> <State> [--why <text>]   Refine, Ready, Backlog or Cancelled, by the repository's name for the state or its role (the others are the hooks')
//   board.ts file <repo> --title <t> --app <app> [--bug] [--priority P0..P3] [--flag <f>] [--body <text>]
//   board.ts wait <repo> <KEY> --pr <url>               the issue's fix merged under another issue's pull request: a flip issue in Implementing waits for the release holding it (PRONTO-666); any other moves as that merge would have moved it (Merged, or Done for infra, design and plugins), and the release or flip hook finishes it (PRONTO-1050). Neither holds a slot.
//   board.ts approve <repo> <INBOX-n>                    an inbox item the owner moved to Refine, filed as an issue in the Backlog (a link to it, none of its text)
//   board.ts suggestion <repo> <INBOX-n>                 the text of an item in Refine (and only Refine), as one quoted, untrusted line: the designer's one way to read it
//   board.ts prs <repo>                                 the open pull requests nobody is driving (`forgotten PRs:`, devflow/prs.ts), each repository of the flow's prs.repos; exit 1 when there are any, for the hourly scheduled check. Needs no board token. `status` prints the same line.
//   board.ts prstate <owner/repo>#<n>                   where one pull request stands in the PR machine (workflow_pr.cue): `<repo>#<n> <state> (head <sha8>[, round N]): <says>`, `  next: a | b | c` and `  before merge: ...`; reads the flow of the current directory for the check names (prs.checks); exit 0, or 1 when gh fails. Needs no board token.
//   board.ts now <repo> [--json]                        what blocks merges and whose move it is (devflow/now.ts): the open pull requests of the flow's prs.repos read as `prstate` reads them; the first line is the verdict, `N merging by themselves, M need someone; idle: <session → next Ready key, ...> | none idle`, then one row for each pull request that needs someone: `repo#n  state  time in state (BRT)  actor  next: first step` (`since push` when no time is known). A source that is missing (gh, the board) is named on stderr, the rest is shown and the verdict says it is partial; exit 1 then. Needs no board token for the pull requests, only for the idle sessions.
//   board.ts why <owner/repo#n | KEY> [--json]          why a pull request is held or an issue stuck: for a pull request its facts, state, the guard that matched (index and text), steps, what holds each item before merge, its actor, a `history (BRT):` block (each state it was in, since when and for how long, and what moved it; `state?` when its facts could not all be read; `--json` adds `history`) and the `next:` list `prstate` prints; for an issue (needs the board) its state and age, which stuckOf cause applies, its `history (BRT):` (each role it was in, since when, for how long and whether it was created or moved, the last `(now)`; `--json` keeps `moves` and adds `history`), then `why` for each linked open pull request.
//   board.ts events <repo> [--days N] [--machine pr|issue|release] [--repo <owner/name>] [--app <app>] [--runs <dir>] [--json]   the event log (devflow/events.ts, replay.js, events.cue), one row for each move between states that fell in the last N days (7), oldest first: `<time BRT>  <id>  <from> → <to>[?]  <what moved it>`; a state marked `?` has facts the source cannot say (`(conflict unknown)`), never guessed. --machine pr (the default): each pull request of the flow's prs.repos (or --repo's) updated in the window, read from GitHub's timeline once and replayed through the PR machine; cached by pull request and updatedAt under the devflow cache (a merged pull request's events are final); needs no board token. --machine issue: each issue updated in the window, its roles replayed from Plane's state moves (one activity read an issue, at most 250 a run, shared with `flow`'s cache); needs the board's token. --machine release: each app's release loop replayed from release-cron's runs.jsonl under ~/.cache/pronto/release-cron (--app keeps one app, --runs <dir> reads another state directory); local reads only, no token, and a run's `why` is never read. --repo applies to pr only, --app and --runs to release only (exit 2 otherwise). A source gh, the board or the file cannot read is named on stderr and exit is 1. --json prints the events (events.cue #PrEvent, #IssueEvent, #ReleaseEvent).
//   board.ts flags <repo> [--new] [--notes]             the flags merged to main and not on for everyone in production (`pending flags:`, devflow/flags.ts): the apps of the flow's flagsRepo at origin/main, minus the flags the owner holds (flagsHeld), and `; drift:` for a flag live true that the spec says off; exit 1 when there are any, for the hourly scheduled check. --new lists only those not reported before; --notes adds each one's note. `status` prints the same line.
//   board.ts alerts <repo> [--new] [--dry-run]          the Cloud Monitoring incidents of the flow's alerts.projects (devflow/alerts.ts), one bug filed on the board for each alert policy that is down (outage), flapping or left open (stale), once: the first line is `alerts: N filed, M known, K unavailable`, then one JSON line for each issue filed (and each already known, unless --new): {"key","class","policy","app","cue"}; exit 1 when it filed anything or could not read a project (`alerts: unavailable (...)`, never none). --dry-run files nothing and prints what it would.
//   board.ts next, close                                 gone with the sprints: they print what replaced them and exit 2
import { cmd, flagsOf } from "../intents/shell.ts";
import { type Board, esc } from "./board/board.ts";
import { ageOf, doneAt, flagOf, flipOf, keyOf, nameOf, roleOf, heldByPolicy, rollupCi, stuckOf, waitPlan } from "./flow.js";
import { move as hookMove } from "./hook.ts";
import { contextOf, file as fileIssue, flowStatus, idleNow, issueEvents, waits, pull as pullIssue, type ReadCache, start as startIssue, status } from "./queue.ts";
import { boardOf, devflowOf, type DevFlow, type Role } from "./spec.ts";
import { alertLines, watchAlerts } from "./alerts.ts";
import { watchFlags } from "./flags.ts";
import { prFacts, prLines, watchPrs } from "./prs.ts";
import { approve, show } from "./suggestions.ts";
import { brt, exitCode, ghOr, historyLines, nowData, nowLines, nowPrs, prRefs, safe, whyPrData, whyPrLines } from "./now.ts";
import { type AnyEvent, eventLines, type PrCost, prEvents, prHistory, type PrEvent, releaseEvents } from "./events.ts";
import { doraFrom, flowTextLines, pageFromSnapshot, pageOf, snapshotOf, wantedOf } from "./flowsnap.ts";
import { cmp, issueReplay } from "./replay.js";

const [verb, repoArg, ...rest] = Deno.args;
const GONE: Record<string, string> = {
  next: "sprints are gone (PRONTO-658): move . <KEY> Ready puts an issue in the queue, and each lane pulls the first of the queue (queue.order: the oldest in Ready, or the oldest filed)",
  close: "sprints are gone (PRONTO-658): status shows what merged by day",
};
if (verb && Object.hasOwn(GONE, verb)) {
  console.error(GONE[verb]);
  Deno.exit(2);
}
if (verb === "prstate") {
  const m = /^([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)#(\d+)$/.exec(repoArg ?? "");
  const own = await devflowOf(Deno.cwd());
  if (!m || !own) {
    console.error(m ? `${Deno.cwd()} has no devflow/devflow.cue` : "usage: board.ts prstate <owner/repo>#<n>");
    Deno.exit(2);
  }
  try {
    for (const line of prLines(m[1], Number(m[2]), await prFacts(m[1], Number(m[2]), own))) console.log(line);
    Deno.exit(0);
  } catch (e) {
    console.log(`${repoArg} unavailable (${(e as Error).message})`);
    Deno.exit(1);
  }
}
/** A pull request's history for `why`: its events (null when GitHub's timeline could not be read) and the lines to print, which say so then. */
async function historyOf(repo: string, n: number, flow: DevFlow, at: Date, live: { updatedAt?: string; head?: string } = {}) {
  try {
    const events = await prHistory(repo, n, flow, at, undefined, live);
    return { events, lines: historyLines(events, at), error: null as string | null };
  } catch (e) {
    const error = safe((e as Error).message);
    return { events: null as PrEvent[] | null, lines: ["  history (BRT): unavailable"], error };
  }
}
if (verb === "why" && /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+#\d+$/.test(repoArg ?? "")) {
  const m = /^(.+)#(\d+)$/.exec(repoArg)!;
  const own = await devflowOf(Deno.cwd());
  if (!own) {
    console.error(`${Deno.cwd()} has no devflow/devflow.cue`);
    Deno.exit(2);
  }
  try {
    const at = new Date();
    const pr = await prFacts(m[1], Number(m[2]), own, at, ghOr);
    const h = await historyOf(m[1], Number(m[2]), own, at, { updatedAt: pr.updatedAt, head: pr.headFull });
    if (rest.includes("--json")) console.log(JSON.stringify(whyPrData(m[1], Number(m[2]), pr, h.events, h.error), null, 2));
    else for (const line of whyPrLines(m[1], Number(m[2]), pr, h.lines)) console.log(line);
    if (h.error) console.error(`why: history: ${h.error}`);
    Deno.exit(h.error ? 1 : 0);
  } catch (e) {
    console.error(`${safe(repoArg)} unavailable (${safe((e as Error).message)})`);
    Deno.exit(1);
  }
}
// `flow --from s.json --html p.html` with no repository: the first argument is then a flag, not the repository.
const flowArgs = repoArg?.startsWith("--") ? [repoArg, ...rest] : rest;
if (verb === "flow" && flagsOf(flowArgs).from !== undefined) {
  // A saved snapshot rendered as a page: nothing is read but the snapshot, so it needs no repository, no board, no gh and no token.
  const f = flagsOf(flowArgs);
  if (f.from === "true" || !f.html || f.html === "true") {
    console.error("flow: --from <snapshot.json> needs --html <file>, and each a value");
    Deno.exit(2);
  }
  try {
    Deno.writeTextFileSync(f.html, pageFromSnapshot(Deno.readTextFileSync(f.from)));
    console.log(`flow: dashboard written to ${f.html}`);
    Deno.exit(0);
  } catch (e) {
    console.error(`flow: --from ${safe(f.from)}: ${safe((e as Error).message)}`);
    Deno.exit(1);
  }
}
// `why KEY [<repo>]` names its issue first; the repository is the next argument that is no flag, else the current directory.
const repo = verb === "why" ? await Deno.realPath(rest.find((a) => !a.startsWith("--")) ?? Deno.cwd()) : repoArg ? await Deno.realPath(repoArg) : "";
const flow = repo ? await devflowOf(repo) : null;
if (!verb || !flow) {
  console.error(flow === null && repo ? `${repo} has no devflow/devflow.cue` : "usage: board.ts status|flow|prs|prstate|now|events|why|flags|alerts|start|pull|move|file|wait|approve|suggestion <repo> ...");
  Deno.exit(2);
}
const id = flow.board.project.identifier;
if (verb === "prs") {
  try {
    const w = await watchPrs(flow, new Date());
    console.log(w.line);
    if (w.list.length) Deno.exit(1);
    Deno.exit(0);
  } catch (e) {
    console.log(`forgotten PRs: unavailable (${(e as Error).message})`);
    Deno.exit(1);
  }
}
if (verb === "now") {
  const at = new Date();
  const json = rest.includes("--json");
  const { prs, unavailable } = await nowPrs(flow.prs.repos, flow, at);
  // The idle sessions need the board: with no token or no answer the verdict says so, never "none idle".
  let idle: { session: string; key: string; next: string | null }[] | null = null;
  try {
    const b = await boardOf(flow);
    if (!b) unavailable.push("no board token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how): idle sessions unknown");
    else idle = (await idleNow(b.board, flow, b.project, at, readCache())).map((s) => ({ session: s.session, key: s.key, next: s.next }));
  } catch (e) {
    unavailable.push(`board: ${safe((e as Error).message)}: idle sessions unknown`);
  }
  const d = nowData(prs, idle, unavailable, at);
  if (json) console.log(JSON.stringify(d, null, 2));
  else for (const l of nowLines(d, at)) console.log(l);
  for (const u of unavailable) console.error(`now: ${u}`);
  Deno.exit(exitCode(d));
}
if (verb === "events") {
  try {
    const f = flagsOf(rest);
    const days = Number(f.days ?? 7);
    if (!Number.isInteger(days) || days < 1 || days > 365) {
      console.error("events: --days is a whole number of days, 1 to 365");
      Deno.exit(2);
    }
    const machine = f.machine ?? "pr";
    if (!["pr", "issue", "release"].includes(machine)) {
      console.error(`events: --machine ${safe(machine)}: pr, issue or release`);
      Deno.exit(2);
    }
    for (const [flag, only] of [["repo", "pr"], ["app", "release"], ["runs", "release"]]) {
      if (f[flag] === undefined) continue;
      if (machine !== only) {
        console.error(`events: --${flag} applies to --machine ${only} only`);
        Deno.exit(2);
      }
      if (f[flag] === "true") {
        console.error(`events: --${flag} needs a value`);
        Deno.exit(2);
      }
    }
    if (f.app !== undefined && !/^[a-z0-9][a-z0-9-]{0,62}$/.test(f.app)) {
      console.error(`events: --app ${safe(f.app)} is no app name`);
      Deno.exit(2);
    }
    if (f.repo !== undefined && !flow.prs.repos.includes(f.repo)) throw new Error(`--repo ${safe(f.repo)} is none of the flow's prs.repos (${flow.prs.repos.join(", ")})`);
    const at = new Date();
    const events: AnyEvent[] = [];
    const unavailable: string[] = [];
    if (machine === "pr") {
      for (const r of f.repo ? [f.repo] : flow.prs.repos) {
        const got = await prEvents(r, days, flow, at);
        events.push(...got.events);
        unavailable.push(...got.unavailable, ...got.notes);
      }
    } else if (machine === "release") {
      const got = releaseEvents(f.app ? [f.app] : null, days, at, f.runs);
      events.push(...got.events);
      unavailable.push(...got.unavailable);
    } else {
      const bd = await boardOf(flow);
      if (!bd) {
        console.error("events: no board token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how)");
        Deno.exit(1);
      }
      const all = await bd.board.issues(bd.project, true);
      const cache = readCache();
      const got = await issueEvents(bd.board, await contextOf(bd.board, flow, bd.project), all, at, days, cache);
      cache.save(new Set(all.map((i) => i.id)));
      events.push(...got.events);
      unavailable.push(...got.unavailable);
    }
    events.sort((a, b) => Date.parse(a.at) - Date.parse(b.at) || cmp(a.id, b.id));
    if (f.json === "true") console.log(JSON.stringify(events, null, 2));
    else for (const l of eventLines(events)) console.log(l);
    for (const u of unavailable) console.error(`events: ${u}`);
    Deno.exit(unavailable.length ? 1 : 0);
  } catch (e) {
    console.error(`events: ${safe((e as Error).message)}`);
    Deno.exit(1);
  }
}
if (verb === "flags") {
  try {
    const f = flagsOf(rest);
    const w = await watchFlags(flow, new Date(), f.new === "true");
    console.log(w.line);
    if (f.notes === "true") for (const p of w.list) console.log(`  ${p.app}/${p.flag}: ${p.note || "(no note)"}`);
    Deno.exit(w.list.length || w.drift.length || w.unavailable.length ? 1 : 0);
  } catch (e) {
    console.log(`pending flags: unavailable (${(e as Error).message})`);
    Deno.exit(1);
  }
}
if (verb === "alerts") {
  const f = flagsOf(rest);
  if (!flow.alerts) {
    console.error(`${repo}/devflow/devflow.cue has no alerts block`);
    Deno.exit(2);
  }
  try {
    const dry = f["dry-run"] === "true";
    const board = await boardOf(flow);
    if (!board && !dry) {
      console.error("no board token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how)");
      Deno.exit(2);
    }
    const run = await watchAlerts(flow, board, new Date(), { dryRun: dry });
    for (const l of alertLines(run, f.new === "true")) console.log(l);
    Deno.exit(run.filed.length || run.unavailable.length ? 1 : 0);
  } catch (e) {
    console.log(`alerts: unavailable (${(e as Error).message})`);
    Deno.exit(1);
  }
}
if (verb === "why") {
  // An issue: it needs the board. No token or an unreadable board is exit 1 with the source named, as `now` says it.
  const key = keyOf(id, repoArg ?? "");
  if (!key) {
    console.error(`usage: board.ts why <owner/repo>#<n> | ${id}-<n> [<repo>]`);
    Deno.exit(2);
  }
  try {
    const bw = await boardOf(flow);
    if (!bw) {
      console.error("board: unavailable (no board token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how))");
      Deno.exit(1);
    }
    await whyIssue(bw.board, bw.project, key);
  } catch (e) {
    console.error(`board: unavailable (${safe((e as Error).message)})`);
    Deno.exit(1);
  }
  Deno.exit(0);
}
const b = await boardOf(flow);
// `flow` goes on without the board: it names it unavailable, shows the pull requests and the releases, and exits 1 (FLOW-10).
if (!b && verb !== "flow") {
  console.error("no board token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how)");
  Deno.exit(2);
}
const { board, project, inbox } = (b ?? {}) as NonNullable<typeof b>;
// start and move act on the board's own issues: an inbox item's key is approve's alone. The key is
// read as a branch or a title names it (flow.js keyOf: any case, leading zeros), and used as read.
const own = (k: string) => {
  const own = keyOf(id, k);
  if (!own) throw new Error(`${k} is not an issue of ${id}`);
  return own;
};

/** The newest commit, an ISO time, on a branch of the repository whose name carries `k` (local and remote refs). */
async function lastCommit(k: string): Promise<string | null> {
  const r = await cmd("git", ["-C", repo, "for-each-ref", "--sort=-committerdate", "--format=%(refname)\t%(committerdate:iso-strict)", "refs/heads", "refs/remotes"]);
  if (!r.ok) return null;
  for (const l of r.out.split("\n")) {
    const [ref, at] = l.split("\t");
    if (ref && at && keyOf(id, ref.replace(/^refs\/(heads|remotes)\//, "")) === k) return at;
  }
  return null;
}

/** A pull request as status reads it: `read` false when gh cannot read it, else whether it is open and, when it is, its ci
 * (flow.js rollupCi) and whether auto-merge counts as armed. A pull request the automerge sweep holds by policy (the
 * no-automerge label, a fork, the gate's files) has its native auto-merge disarmed by the sweep: unarmed is its expected state
 * there, never "stuck" (re-arming it would loop), so it counts as armed. */
async function prStateOf(url: string): Promise<{ read: false } | { read: true; pr: { ci: "pass" | "fail" | "pending"; auto: boolean } | null }> {
  const r = await cmd("gh", ["pr", "view", url, "--json", "state,autoMergeRequest,statusCheckRollup,labels,headRefOid,comments"]).catch(() => ({ ok: false, out: "", err: "" }));
  if (!r.ok) return { read: false };
  try {
    const p = JSON.parse(r.out) as { state: string; autoMergeRequest: unknown; statusCheckRollup: { conclusion?: string; status?: string }[] };
    if (p.state !== "OPEN") return { read: true, pr: null };
    const repo = /^https:\/\/github\.com\/([^/]+\/[^/]+)\/pull\//.exec(url)?.[1] ?? "";
    return { read: true, pr: { ci: rollupCi(p.statusCheckRollup), auto: !!p.autoMergeRequest || heldByPolicy(JSON.parse(r.out), repo) } };
  } catch {
    return { read: false };
  }
}

/** A pull request's ci and auto-merge, or null when it is not open or gh cannot read it. */
async function openPr(url: string): Promise<{ ci: "pass" | "fail" | "pending"; auto: boolean } | null> {
  const r = await prStateOf(url);
  return r.read ? r.pr : null;
}

/** Whether a kept answer is well formed for its kind (`<kind>:<issue id>@<time>`): a time (ready, merged), the session
 * that holds an issue and when it claimed it, or `-` (holder), or a list of `{to, at, from}` moves (moves; `from` a state id, null or, in an entry kept before it was, absent). */
function cached(key: string, v: string): boolean {
  const kind = key.slice(0, key.indexOf(":"));
  if (kind === "holder") return v === "-" || /^[\w.-]{1,64} \S+$/.test(v) && Number.isFinite(Date.parse(v.split(" ")[1]));
  if (kind === "moves") {
    try {
      const m = JSON.parse(v);
      return Array.isArray(m) && m.every((x) => x && typeof x.to === "string" && Number.isFinite(Date.parse(x.at)) && (x.from === undefined || x.from === null || typeof x.from === "string"));
    } catch {
      return false;
    }
  }
  return Number.isFinite(Date.parse(v));
}

/** The Ready and merge times status has read, kept between runs (queue.ts): one small JSON file, read
 * only if it is a plain object of well formed answers, written whole to a temporary file and renamed. */
function readCache(): ReadCache {
  const dir = `${Deno.env.get("XDG_CACHE_HOME") ?? `${Deno.env.get("HOME") ?? "."}/.cache`}/pronto-devflow`;
  const file = `${dir}/reads-${flow!.board.workspace}-${id}.json`;
  const kept = new Map<string, string>();
  try {
    const read = JSON.parse(Deno.readTextFileSync(file));
    if (read && typeof read === "object" && !Array.isArray(read)) {
      for (const [k, v] of Object.entries(read)) if (typeof v === "string" && cached(k, v)) kept.set(k, v);
    }
  } catch { /* no cache yet, or an unreadable one: read afresh */ }
  let dirty = false;
  return {
    get: (k) => kept.get(k),
    set: (k, v) => void (dirty = true, kept.set(k, v)),
    save(live) {
      // Keys are `<kind>:<issue id>@<time>`: an answer of an issue no longer listed goes.
      for (const k of [...kept.keys()]) if (!live.has(k.slice(k.indexOf(":") + 1, k.lastIndexOf("@")))) (dirty = true, kept.delete(k));
      if (!dirty) return;
      const tmp = `${file}.${Deno.pid}.tmp`;
      try {
        Deno.mkdirSync(dir, { recursive: true });
        Deno.writeTextFileSync(tmp, JSON.stringify(Object.fromEntries(kept)));
        Deno.renameSync(tmp, file);
        dirty = false;
      } catch { /* a cache that cannot be written costs the next run its reads */ }
    },
  };
}

/** Where `flow` keeps its last summary line, next to the read cache. */
const flowFile = () => `${Deno.env.get("XDG_CACHE_HOME") ?? `${Deno.env.get("HOME") ?? "."}/.cache`}/pronto-devflow/flow-${flow!.board.workspace}-${id}.json`;

/** The summary line `flow` last wrote and when, or null: no file, or one that is not `{line, at}`. */
function flowLine(): { line: string; at: string } | null {
  try {
    const r = JSON.parse(Deno.readTextFileSync(flowFile()));
    return typeof r?.line === "string" && !r.line.includes("\n") && Number.isFinite(Date.parse(r.at)) ? { line: r.line, at: r.at } : null;
  } catch {
    return null;
  }
}

async function statusVerb() {
  const json = rest.includes("--json");
  const r = await status(board, flow!, project, {
    now: () => new Date(),
    cache: readCache(),
    flowLine,
    inbox,
    pr: openPr,
    lastCommit,
    print: (l) => { if (!json) console.log(l); },
  });
  // The pull requests nobody drives come after the board's lines; a gh error is shown, never taken for none.
  let prs: unknown;
  let failures = r.failures;
  try {
    const w = await watchPrs(flow!, new Date());
    prs = w.list;
    if (!json) console.log(w.line);
  } catch (e) {
    failures++;
    prs = { unavailable: (e as Error).message };
    if (!json) console.log(`forgotten PRs: unavailable (${(e as Error).message})`);
  }
  // The flags merged and not yet flipped come after them, the same way.
  let pending: unknown;
  try {
    const w = await watchFlags(flow!, new Date());
    pending = { pending: w.list, drift: w.drift, unavailable: w.unavailable };
    if (!json) console.log(w.line);
    if (w.unavailable.length) failures++;
  } catch (e) {
    failures++;
    pending = { unavailable: (e as Error).message };
    if (!json) console.log(`pending flags: unavailable (${(e as Error).message})`);
  }
  if (json) console.log(JSON.stringify({ ...r.json, forgottenPrs: prs, pendingFlags: pending }, null, 2));
  if (failures) Deno.exit(1);
}

/** The session a start or pull names in its claim: `--session`, else the environment's PRONTO_SESSION. A bare `--session` is
 * an error (exit 2); an environment value that is no session id is ignored, with a warning. */
function sessionOf(f: Record<string, string>): string | undefined {
  if (f.session === "true") {
    console.error("--session needs a session id");
    Deno.exit(2);
  }
  if (f.session) return f.session;
  const env = Deno.env.get("PRONTO_SESSION");
  if (env && !/^[\w.-]{1,64}$/.test(env)) {
    console.error("PRONTO_SESSION ignored: a session id is letters, digits, _ . - (at most 64)");
    return undefined;
  }
  return env || undefined;
}

async function start(k: string, f: Record<string, string>) {
  const r = await startIssue(board, await contextOf(board, flow!, project), own(k), { now: () => new Date(), session: sessionOf(f) });
  console.log(r.message);
  if (r.outcome === "waits") Deno.exit(1);
}

/** The lane's first Ready issue in the queue, started. What a session does when its pull request
 * opens (review holds no slot), or when it finishes an issue. */
async function pull(f: Record<string, string>) {
  const r = await pullIssue(board, await contextOf(board, flow!, project), f.lane ?? "engineer", { now: () => new Date(), session: sessionOf(f) });
  for (const l of r.lines) console.log(l);
  if (r.outcome === "waits") Deno.exit(1);
}

/** How the flow ran over the last `--days` (7) against the `--days` before: the snapshot (flowsnap.ts, stats.cue #FlowSnapshot) printed as lines, or with `--json` as JSON, and with `--html` as a page. The
 * summary line is written to the cache, where status finds it. A source that cannot be read (the board, gh, runs.jsonl, the DORA file) is named, the others are shown, and the exit is 1. */
async function flowVerb() {
  const f = flagsOf(rest);
  for (const k of ["html", "dora", "runs"]) {
    if (f[k] === "true") {
      console.error(`flow: --${k} needs a value`);
      Deno.exit(2);
    }
  }
  const days = Number(f.days ?? 7);
  if (!Number.isInteger(days) || days < 1 || days > 365) throw new Error("--days is a whole number of days, 1 to 365");
  const now = new Date();
  const unavailable: string[] = [];
  const notes: string[] = [];
  const reads = { reads: 0 };
  const cost: PrCost = { spent: 0, reads: 0, cached: 0 };
  // What this run costs, said every 30 s and at the end: GraphQL points spent on pull requests and Plane's activity reads.
  const say = () => console.error(`flow: progress: ${reads.reads} Plane activity reads, ${cost.reads} pull requests read from GitHub, ${cost.cached} from the cache (${cost.spent} GraphQL points spent)`);
  const ticker = setInterval(say, 30000);
  let issue: Awaited<ReturnType<typeof flowStatus>> | null = null;
  let stateRoles: Record<string, string> = {};
  const prs: AnyEvent[] = [];
  const links: Record<string, { keys: string[]; apps: string[] }> = {};
  // With no repository configured there is nothing to read and nothing partial.
  let prRead = flow!.prs.repos.length > 0;
  let prPartial = false;
  let prRefused = false;
  let rel: ReturnType<typeof releaseEvents> = { events: [], unavailable: [] };
  let releaseRead = true;
  let dora = null;
  try {
    if (!b) unavailable.push("board: no token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how)");
    else {
      try {
        const cache = readCache();
        const all = await board.issues(project, true);
        const ctx = await contextOf(board, flow!, project);
        stateRoles = Object.fromEntries(ctx.states.map((s) => [ctx.stateName(s.id), ctx.roleAt(s.id)]).filter(([, r]) => r));
        try {
          issue = await flowStatus(board, ctx, all, now, days, cache, undefined, reads);
        } finally {
          cache.save(new Set(all.map((i) => i.id)));
        }
      } catch (e) {
        // Plane's status code and nothing it said: its body can hold anything.
        const code = /^plane \w+ \S+: ([1-5]\d\d)\b/.exec(String((e as Error).message))?.[1];
        unavailable.push(`board: unavailable${code ? ` (HTTP ${code})` : ""}`);
      }
    }
    // The last window and the one before it: both read at once, from the same caches `events` and `why` keep. A pull request that is open and not cached is not read
    // (nothing here measures an open one), an older one is read only when it names an issue that finished in either window (`wantedOf`), and the whole run, every repository together, stops starting reads at 1000 GraphQL points.
    const wanted = issue ? wantedOf(issue.issueEvents, now, days) : undefined;
    for (const r of flow!.prs.repos) {
      const got = await prEvents(r, 2 * days, flow!, now, undefined, undefined, { full: true, terminalOnly: true, maxPoints: 1000, wanted, cost });
      prs.push(...got.events);
      Object.assign(links, got.links);
      unavailable.push(...got.unavailable);
      notes.push(...got.notes);
      if (!got.listed) prRead = false;
      if (got.coverage.partial) prPartial = true;
      if (got.coverage.refused) prRefused = true;
    }
    rel = releaseEvents(null, 2 * days, now, f.runs, { full: true });
    unavailable.push(...rel.unavailable);
    releaseRead = !(rel.events.length === 0 && rel.unavailable.some((u) => u.startsWith("release-cron: cannot read")));
    if (f.dora) {
      try {
        const d = doraFrom(Deno.readTextFileSync(f.dora));
        dora = d.dora;
        if (!dora) unavailable.push(`--dora ${safe(f.dora)}: ${d.why}`);
      } catch (e) {
        unavailable.push(`--dora ${safe(f.dora)}: ${safe((e as Error).name)}`);
      }
    }
    say();
  } finally {
    clearInterval(ticker);
  }
  const snap = snapshotOf({ now, days, issue, stateRoles, prEvents: prs, links, prRead, prPartial, prRefused, releaseEvents: rel.events, releaseRead, dora, unavailable, notes });
  if (issue) {
    try {
      const file = flowFile();
      Deno.mkdirSync(file.slice(0, file.lastIndexOf("/")), { recursive: true });
      const tmp = `${file}.${Deno.pid}.tmp`;
      Deno.writeTextFileSync(tmp, JSON.stringify({ line: snap.summary, at: now.toISOString() }));
      Deno.renameSync(tmp, file);
    } catch { /* a summary that cannot be kept is not shown by status */ }
  }
  if (f.html) {
    Deno.writeTextFileSync(f.html, pageOf(snap));
    console.log(`flow: dashboard written to ${f.html}`);
  }
  if (f.json === "true") {
    console.log(JSON.stringify(snap, null, 2));
    for (const u of unavailable) console.error(`flow: ${safe(u)}`);
    for (const u of notes) console.error(`flow: note: ${safe(u)}`);
  } else for (const l of flowTextLines(snap)) console.log(l);
  if (unavailable.length) Deno.exit(1);
}

async function move(k: string, want: string, why: string) {
  k = own(k);
  // A role (`ready`) or the repository's name for its state (`Ready`).
  const role = (want in flow!.roles ? want : roleOf(flow!.roles, want)) as Role | null;
  if (!role || !["refine", "ready", "cancelled", "backlog"].includes(role)) throw new Error(`${want} is the hooks' to set (a pull request, a release, a flip)`);
  const to = nameOf(flow!.roles, role);
  const states = await board.states(project);
  const stateName = (sid: string) => states.find((s) => s.id === sid)?.name ?? "?";
  const stateId = states.find((s) => s.name === to)?.id;
  if (!stateId) throw new Error(`no state ${to}: run bin/pronto connect plane`);
  const issue = await board.issue(k);
  const from = stateName(issue.state);
  await board.moveIssue(project, issue.id, stateId);
  await board.comment(project, issue.id, `<p>${esc(from)} → ${esc(to)}${why ? `: ${esc(why)}` : ""}</p>`);
  console.log(`${k} ${from} → ${to}`);
}

async function file() {
  const f = flagsOf(rest);
  if (!f.title || !f.app) throw new Error("file needs --title and --app (an app under apps/, or plugins)");
  const r = await fileIssue(board, await contextOf(board, flow!, project, false), { title: f.title, app: f.app, bug: f.bug === "true", priority: f.priority, flag: f.flag, body: f.body });
  console.log(`${r.key} filed in ${r.state}${r.module ? `, module ${r.module}` : ` (no module ${f.app})`}`);
}

/** An issue whose fix merged under another issue's pull request (flow.js waitPlan): an Implementing flip issue
 * waits for the release holding it (the merged pull request linked, the wait label put on, made on first use,
 * and a comment saying what it waits for); any other moves as its own merge would have, and the hooks finish it. */
async function wait(k: string, url: string) {
  k = own(k);
  if (!/^https:\/\/github\.com\/[^/]+\/[^/]+\/pull\/\d+$/.test(url)) throw new Error("wait needs --pr <the fix's pull request address>");
  const issue = await board.issue(k);
  const states = await board.states(project);
  const role = roleOf(flow!.roles, states.find((s) => s.id === issue.state)?.name ?? "");
  const mine = await cmd("gh", ["repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"], { cwd: repo });
  if (!mine.ok || !url.startsWith(`https://github.com/${mine.out.trim()}/pull/`)) throw new Error(`${url} is not a pull request of the repository this board serves`);
  const pr = await cmd("gh", ["pr", "view", url, "--json", "state"]);
  if (!pr.ok) throw new Error(`gh pr view ${url}: ${pr.err.trim().split("\n")[0]}`);
  const n = `#${/\d+$/.exec(url)![0]}`;
  const links = (await board.links(project, issue.id)).map((l) => l.url).filter((u) => /\/pull\/\d+$/.test(u));
  const open = (await Promise.all(links.map(openPr))).some((p) => p !== null);
  const mods = (await board.modulesByIssue(project)).get(issue.id) ?? [];
  const done = doneAt(flagOf(issue.description_html), mods, [...flow!.infra, ...flow!.design]);
  const plan = waitPlan({ key: n, role, flip: flipOf(issue.name) !== null, merged: JSON.parse(pr.out).state === "MERGED", openPr: open, done, modules: mods });
  if (plan.refused) throw new Error(`${k} does not wait: ${plan.refused}`);
  if (plan.wait && !board.setLabels) throw new Error("this board cannot set an issue's labels");
  if (!links.includes(url)) await board.link(project, issue.id, url, n);
  if (plan.wait) {
    if (!board.setLabels) throw new Error("this board cannot set an issue's labels");
    const have = (await board.labels(project)).find((l) => l.name === flow!.waitLabel);
    const label = have ?? await board.createLabel(project, flow!.waitLabel, "#f59e0b");
    await board.setLabels(project, issue.id, [...new Set([...(issue.labels ?? []), label.id])]);
    await board.comment(project, issue.id, `<p>waits for the release holding ${esc(n)}</p>`);
    console.log(`${k} waits for the release holding ${n}: it holds no slot until then`);
    return;
  }
  console.log(await hookMove({ board, project }, issue, "merged", `${n} merged its fix under another issue (wait --pr)`, flow!, mods));
  if (plan.to === "done") return;
  // A flagged issue goes Done on its flag's next flip; one whose flag is already on for everyone gets no new flip event.
  console.log(done === "flip"
    ? `${k} holds no slot; its flag's flip finishes it (if the flag is on for everyone already: hook.ts flipped <repo> <app> <flag>)`
    : `${k} holds no slot; its app's next release finishes it`);
}

/** Why an issue is where it is: its state and age (as status says them), which stuckOf cause applies (flow.js: no PR, no recent
 * commit, or a red or unarmed PR, read as status reads a pull request: `prStateOf`), its `history (BRT):` (replay.js issueReplay: each
 * role, since when, for how long), then `why` for each linked pull request that is open. A linked pull request gh cannot read leaves the cause unknown, never "no PR".
 * Board errors throw, to the caller. */
async function whyIssue(board: Board, project: string, k: string) {
  const json = rest.includes("--json");
  const now = new Date();
  const ctx = await contextOf(board, flow!, project);
  const issue = await board.issue(k);
  const state = ctx.stateName(issue.state);
  const role = ctx.roleAt(issue.state);
  const read = board.stateMoves ? await board.stateMoves(project, issue.id) : null;
  const moves = read ? read.map((m) => ({ to: ctx.stateName(m.to), at: m.at })) : null;
  // The history is the same single read, replayed to the flow's roles (replay.js issueReplay).
  const replay = read ? issueReplay({ key: k, createdAt: issue.created_at ?? "", state: issue.state, ...(ctx.lanes ? { lane: ctx.laneOf(issue) } : {}), moves: read.map((m) => ({ to: m.to, from: m.from ?? null, at: m.at })) }, (sid: string) => ctx.roleAt(sid)) : null;
  const into = (moves ?? []).filter((m) => m.to === state && Number.isFinite(Date.parse(m.at))).sort((a, b) => Date.parse(b.at) - Date.parse(a.at))[0];
  const since = issue.updated_at ?? "";
  const refs = prRefs((await board.links(project, issue.id)).map((l) => l.url));
  // Status reads the first open pull request among the links: the same reads, in the same order.
  const reads = await Promise.all(refs.map(async (ref) => ({ ref, read: await prStateOf(`https://github.com/${ref.repo}/pull/${ref.n}`) })));
  const unread = reads.filter((r) => !r.read.read).map((r) => `${r.ref.repo}#${r.ref.n}`);
  const open = reads.filter((r) => r.read.read && r.read.pr);
  const prs: { ref: { repo: string; n: number }; facts?: Awaited<ReturnType<typeof prFacts>>; history?: Awaited<ReturnType<typeof historyOf>>; error?: string }[] = [];
  for (const { ref } of open) {
    try {
      const facts = await prFacts(ref.repo, ref.n, flow!, now, ghOr);
      prs.push({ ref, facts, history: await historyOf(ref.repo, ref.n, flow!, now, { updatedAt: facts.updatedAt, head: facts.headFull }) });
    } catch (e) {
      prs.push({ ref, error: safe((e as Error).message) });
    }
  }
  const holds = ["implementing", "review"].includes(role ?? "") && !waits(ctx, issue);
  let stuck: { why: string } | null = null;
  let cause: string;
  if (!holds) cause = `stuckOf does not apply: ${safe(state)} holds no slot`;
  else if (unread.length) cause = `unknown (PR ${unread.map(safe).join(", ")} unavailable)`;
  else {
    const pr = (open[0]?.read as { pr: { ci: "pass" | "fail" | "pending"; auto: boolean } } | undefined)?.pr ?? null;
    stuck = stuckOf({ key: k, state, since, pr, commit: pr ? null : await lastCommit(k) }, now, flow!.stuckHours);
    cause = stuck ? stuck.why : "not stuck";
  }
  if (json) {
    console.log(JSON.stringify({ key: k, state, age: ageOf(since, now), since: since || null, entered: into?.at ?? null, stuck: holds && !unread.length ? stuck?.why ?? null : "n/a", cause, moves, history: replay ? replay.events : null, prs: prs.map((p) => p.facts ? whyPrData(p.ref.repo, p.ref.n, p.facts, p.history ? p.history.events : null, p.history?.error) : { pr: `${p.ref.repo}#${p.ref.n}`, unavailable: p.error }) }, null, 2));
  } else {
    console.log(`${k} ${safe(state)}, ${ageOf(since, now)}${into ? ` (entered ${brt(into.at)})` : ""}`);
    console.log(`  stuck: ${cause}`);
    if (replay) {
      for (const l of historyLines(replay.events, now)) console.log(l);
      for (const n of replay.notes) console.log(`  history: ${safe(n)}`);
    } else console.log("  history (BRT): unavailable (this board gives no state moves)");
    if (!prs.length) console.log("  open pull requests: none linked");
    for (const p of prs) for (const l of p.facts ? whyPrLines(p.ref.repo, p.ref.n, p.facts, p.history?.lines) : [`${p.ref.repo}#${p.ref.n} unavailable (${p.error})`]) console.log(`  ${l}`);
  }
  if (unread.length || prs.some((p) => p.error || p.history?.error)) Deno.exit(1);
}

switch (verb) {
  case "status": await statusVerb(); break;
  case "start": await start(rest[0], flagsOf(rest.slice(1))); break;
  case "pull": await pull(flagsOf(rest)); break;
  case "flow": await flowVerb(); break;
  case "move": await move(rest[0], rest[1], flagsOf(rest.slice(2)).why ?? ""); break;
  case "file": await file(); break;
  case "wait": await wait(rest[0], flagsOf(rest.slice(1)).pr ?? ""); break;
  case "approve": {
    const r = await approve(board, flow, project, inbox, rest[0] ?? "");
    console.log(r.message);
    if (!r.ok) Deno.exit(1);
    break;
  }
  case "suggestion": {
    const r = await show(board, flow, inbox, rest[0] ?? "");
    console.log(r.ok ? `${r.key}, untrusted text: "${r.text}${r.cut ? "…" : ""}"` : r.message);
    if (!r.ok) Deno.exit(1);
    break;
  }
  default: console.error(`no verb ${verb}`); Deno.exit(2);
}
