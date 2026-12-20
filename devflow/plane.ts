// Plane's REST API (https://developers.plane.so/api-reference), the few calls the dev flow makes: the
// project, its states, labels, modules and cycles, and an issue's state, comments and links. One
// token, X-API-Key; the token is a member's, made once in Plane's profile settings. The adapter of
// the Board interface (board/board.ts) for kind plane.
import type { Board, Comment, Cycle, Issue, Member, Named, NewIssue, State } from "./board/board.ts";
import { breakerOpen, retryVerdict, tripsBreaker } from "./flow.js";

// An issue's fields the board's verbs read (board.ts): a list of issues asks for these alone.
const LIGHT = "id,name,sequence_id,state,priority,updated_at,created_at,completed_at,labels,parent";
const timeoutMs = () => Number(Deno.env.get("PLANE_TIMEOUT_MS") ?? "") || 30_000;

// PRONTO-1707: ~35 board.ts processes, each retrying on a timeout, kept Plane's one API pod at its CPU
// limit. So every process on the machine shares, in a directory of files: a cap on requests in flight
// (a token file each, held only while a fetch runs), a breaker (down-until) that stops new calls
// while Plane is answering 502, 503, 504 or nothing, and each process has a budget of retries.
export const callsDir = () => Deno.env.get("PLANE_CALLS_DIR") || `${Deno.env.get("HOME") ?? "/tmp"}/.cache/pronto/devflow/plane-calls`;
const concurrency = () => Math.max(1, Number(Deno.env.get("PLANE_CONCURRENCY")) || 8);
const retryBudget = () => Number(Deno.env.get("PLANE_RETRY_BUDGET") ?? "") || 6;
let retriesSpent = 0;

const brt = (ms: number) => new Intl.DateTimeFormat("pt-BR", { timeZone: "America/Sao_Paulo", hour: "2-digit", minute: "2-digit" }).format(ms);
const sleep = (ms: number) => new Promise((ok) => setTimeout(ok, ms));

/** When the machine-wide breaker opens until (ms since the epoch), or null when no call has opened it. */
export async function downUntil(dir: string): Promise<number | null> {
  try {
    return Number(await Deno.readTextFile(`${dir}/down-until`));
  } catch {
    return null;
  }
}

// A module scan can submit dozens of reads at once. Queue them here before starting
// the shared-slot timeout, so the next page cannot jump ahead of a waiting module.
let active = 0;
const waiting: (() => void)[] = [];
async function enter() {
  if (active < concurrency()) active++;
  else await new Promise<void>((resolve) => waiting.push(resolve));
}
function leave() {
  const next = waiting.shift();
  if (next) next();
  else active--;
}

// A process finishing a page can otherwise reclaim its slot while other processes
// sleep. Reserve openings for older waiters. Only createNew grants a slot.
async function takeToken(dir: string, deadline: number) {
  await Deno.mkdir(dir, { recursive: true });
  const ticket = `wait-${Date.now()}-${deadline}-${crypto.randomUUID()}`;
  try {
    for (;;) {
      // Refresh the wait ticket every poll. A killed process cannot run finally;
      // a paused one can recreate its ticket without touching an active call.
      await Deno.writeTextFile(`${dir}/${ticket}`, "");
      let earlier = 0;
      const held = new Set<string>();
      for await (const { name } of Deno.readDir(dir)) {
        if (name.startsWith("call-")) held.add(name);
        const wait = /^wait-\d+-(\d+)-[\da-f-]+$/.exec(name);
        if (!wait || name === ticket) continue;
        try {
          const { mtime } = await Deno.stat(`${dir}/${name}`);
          if (Number(wait[1]) <= Date.now() || (mtime && Date.now() - mtime.getTime() > 2000)) {
            await Deno.remove(`${dir}/${name}`);
          } else if (name < ticket) earlier++;
        } catch (e) {
          if (!(e instanceof Deno.errors.NotFound)) throw e;
        }
      }
      const nonce = crypto.randomUUID();
      const oldest = earlier === 0;
      for (let i = 0; i < concurrency(); i++) {
        const slot = `call-${i}`;
        const path = `${dir}/${slot}`;
        if (held.has(slot)) {
          // Only the oldest waiter reaps tokens left behind by killed calls.
          if (oldest) {
            try {
              if (Date.now() - ((await Deno.stat(path)).mtime?.getTime() ?? Date.now()) > timeoutMs() + 5000) {
                await Deno.rename(path, `${path}.stale-${nonce}`);
                await Deno.remove(`${path}.stale-${nonce}`);
              }
            } catch { /* released meanwhile */ }
          }
          continue;
        }
        if (earlier > 0) {
          earlier--;
          continue;
        }
        try {
          await Deno.writeTextFile(path, nonce, { createNew: true });
          return { path, nonce };
        } catch (e) {
          if (!(e instanceof Deno.errors.AlreadyExists)) throw e;
        }
      }
      if (Date.now() >= deadline) return null;
      await sleep(50 + Math.random() * 100);
    }
  } finally {
    await Deno.remove(`${dir}/${ticket}`).catch(() => {});
  }
}

/** Gives a slot back, only if the file is still ours: a taken-over token is another call's now. */
async function giveToken(t: { path: string; nonce: string }) {
  try {
    if ((await Deno.readTextFile(t.path)) === t.nonce) await Deno.remove(t.path);
  } catch { /* already gone */ }
}

/** Opens the shared breaker for a failure that says Plane is down (30 s) or that the key is limited (a 429: what Plane's Retry-After says, else a minute, at most 2): new calls wait it out instead of asking again at once. It never shortens a breaker already open. */
export async function tripBreaker(dir: string, failure: number | "timeout" | "network", retryAfter: number | null, now = Date.now()) {
  const ms = tripsBreaker(failure) ? 30_000 : failure === 429 ? Math.min(retryAfter ?? 60_000, 120_000) : 0;
  if (!ms) return null;
  const open = await downUntil(dir);
  const until = Math.max(now + ms, Number.isFinite(open) ? open! : 0);
  return Deno.writeTextFile(`${dir}/down-until`, String(until)).then(() => until, () => null);
}

// Plane routes alternate resource names and IDs. Only known resource names can reach stderr.
const resources = new Set(["workspaces", "projects", "members", "states", "labels", "modules", "module-issues", "cycles", "cycle-issues", "issues", "activities", "comments", "links"]);
function operation(path: string) {
  const route = path.split("?", 1)[0];
  if (route === "/users/me/") return route;
  return route.split("/").map((part, i) => !part || (i % 2 && resources.has(part)) ? part : ":id").join("/");
}

export class Plane implements Board {
  constructor(readonly origin: string, readonly workspace: string, private readonly token: string) {}

  // deno-lint-ignore no-explicit-any
  private async call(method: string, path: string, body?: unknown, page = 1): Promise<any> {
    const url = path.startsWith("http") ? path : `${this.origin}/api/v1${path}`;
    const dir = callsDir();
    const report = (kind: string, start: number, until: number | null) => {
      const breaker = until === null ? "no-trip" : `open until=${until}`;
      console.error(`plane: ${kind} elapsed=${Math.round(performance.now() - start)}ms ${method} ${operation(path)} page=${page} breaker=${breaker}`);
    };
    const checkBreaker = async () => {
      const until = await downUntil(dir);
      if (until !== null && breakerOpen(until, Date.now())) throw new Error(`plane unavailable until ${brt(until)} BRT (${method} ${path})`);
    };
    for (let attempt = 0; ; attempt++) {
      await enter();
      let token;
      try {
        // Another process can open the breaker during the wait. Retries already back off.
        if (attempt === 0) await checkBreaker();
        const waitingSince = performance.now();
        token = await takeToken(dir, Date.now() + timeoutMs());
        if (!token) {
          report("local-slot", waitingSince, null);
          throw new Error(`plane: no request slot free in ${timeoutMs() / 1000} s (${concurrency()} in flight on this machine, ${dir})`);
        }
        if (attempt === 0) await checkBreaker();
      } catch (e) {
        if (token) await giveToken(token);
        leave();
        throw e;
      }
      // Each call waits PLANE_TIMEOUT_MS at most (30 s): one that never answers held a verb for ever
      // (PRONTO-341). flow.js askAgain says which failures are asked again: a 429 (Plane limits a
      // token's calls a minute, env.api_key_rate_limit), and a timeout, a lost connection or a 5xx of
      // a call that is the same twice; never a POST that may have been made.
      let failure: number | "timeout" | "network";
      let text = "";
      let ok = false;
      let retryAfter: number | null = null;
      const started = performance.now();
      try {
        const r = await fetch(url, {
          method,
          headers: { "X-API-Key": this.token, "Content-Type": "application/json", Accept: "application/json" },
          body: body === undefined ? undefined : JSON.stringify(body),
          signal: AbortSignal.timeout(timeoutMs()),
        });
        text = await r.text();
        ok = r.ok;
        const ra = Number(r.headers.get("retry-after"));
        retryAfter = Number.isFinite(ra) && ra > 0 ? ra * 1000 : null;
        failure = r.status;
      } catch (e) {
        failure = e instanceof DOMException && (e.name === "TimeoutError" || e.name === "AbortError") ? "timeout" : "network";
        text = String(e);
      }
      try {
        if (!ok) {
          const until = await tripBreaker(dir, failure, retryAfter);
          report(typeof failure === "number" ? `http ${failure}` : failure === "network" ? "transport" : "timeout", started, until);
        }
      } finally {
        await giveToken(token);
        leave();
      }
      if (ok) {
        if (!text) return null;
        try {
          return JSON.parse(text);
        } catch {
          report(`http ${failure}`, started, null);
          throw new Error(`${method} ${path}: bad JSON (${failure})`);
        }
      }
      let wait = retryVerdict(method, failure, attempt, retriesSpent, retryBudget());
      wait = wait === null ? null : wait * (0.5 + Math.random() / 2); // jitter, so processes that failed together do not ask together
      // A 429 of a read says how long to wait: wait it out (at most 2 minutes), not a guess.
      if (wait !== null && failure === 429 && method === "GET" && retryAfter) wait = Math.min(retryAfter, 120_000);
      if (wait === null) throw new Error(`plane ${method} ${path}: ${failure} ${text.slice(0, 300)}${retriesSpent >= retryBudget() ? ` (retry budget of ${retryBudget()} spent)` : ""}`);
      retriesSpent++;
      await sleep(wait);
    }
  }

  /** Every page of a list. */
  private async all<T>(path: string): Promise<T[]> {
    const out: T[] = [];
    let cursor = "";
    for (let number = 1; ; number++) {
      const sep = path.includes("?") ? "&" : "?";
      const page = await this.call("GET", `${path}${sep}per_page=100${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ""}`, undefined, number);
      if (Array.isArray(page)) return page as T[];
      out.push(...(page.results ?? []));
      if (!page.next_page_results || !page.next_cursor) return out;
      cursor = page.next_cursor;
    }
  }

  private ws = () => `/workspaces/${this.workspace}`;
  private p = (project: string) => `${this.ws()}/projects/${project}`;

  me = () => this.call("GET", "/users/me/") as Promise<Member>;
  members = (project: string) => this.all<Member>(`${this.p(project)}/members/`);
  projects = () => this.all<Named & { identifier: string }>(`${this.ws()}/projects/`);
  createProject = (name: string, identifier: string) => this.call("POST", `${this.ws()}/projects/`, { name, identifier, network: 0 }) as Promise<Named>;
  enableFeatures = async (project: string) => void (await this.call("PATCH", `${this.p(project)}/`, { cycle_view: true, module_view: true }));

  states = (project: string) => this.all<State>(`${this.p(project)}/states/`);
  createState = (project: string, s: { name: string; group: string; color: string; description?: string }) => this.call("POST", `${this.p(project)}/states/`, s);
  updateState = (project: string, id: string, fields: Record<string, unknown>) => this.call("PATCH", `${this.p(project)}/states/${id}/`, fields);
  setDefaultState = (project: string, id: string) => this.updateState(project, id, { default: true });

  labels = (project: string) => this.all<Named>(`${this.p(project)}/labels/`);
  createLabel = (project: string, name: string, color: string) => this.call("POST", `${this.p(project)}/labels/`, { name, color }) as Promise<Named>;

  modules = (project: string) => this.all<Named>(`${this.p(project)}/modules/`);
  createModule = (project: string, name: string, description: string) => this.call("POST", `${this.p(project)}/modules/`, { name, description }) as Promise<Named>;
  addToModule = (project: string, module: string, issues: string[]) => this.call("POST", `${this.p(project)}/modules/${module}/module-issues/`, { issues });
  // Only the ids: a whole issue is ten times the bytes, and Plane answers by the byte (PRONTO-341).
  private moduleIssues = (project: string, module: string) => this.all<{ id: string }>(`${this.p(project)}/modules/${module}/module-issues/?fields=id`);
  /** Each issue's modules, by name: read from the modules, since an issue's own fields may not say.
   * The modules are read at once, not one after another (17 in turn took 14 s, PRONTO-341). */
  async modulesByIssue(project: string): Promise<Map<string, string[]>> {
    const by = new Map<string, string[]>();
    const mods = await this.modules(project);
    const issues = await Promise.all(mods.map((m) => this.moduleIssues(project, m.id)));
    mods.forEach((m, x) => {
      for (const i of issues[x]) by.set(i.id, [...(by.get(i.id) ?? []), m.name]);
    });
    return by;
  }

  cycles = (project: string) => this.all<Cycle>(`${this.p(project)}/cycles/`);
  createCycle = (project: string, name: string, start: string, end: string, owner: string) =>
    this.call("POST", `${this.p(project)}/cycles/`, { name, start_date: start, end_date: end, project_id: project, owned_by: owner }) as Promise<Cycle>;
  cycleIssues = (project: string, cycle: string) => this.all<Issue>(`${this.p(project)}/cycles/${cycle}/cycle-issues/?fields=${LIGHT}`);
  removeFromCycle = (project: string, cycle: string, issue: string) => this.call("DELETE", `${this.p(project)}/cycles/${cycle}/cycle-issues/${issue}/`);
  // Plane refuses to edit a cycle whose end has passed. Nothing in the verbs calls this any more (PRONTO-658).
  setCycleEnd = (project: string, cycle: string, end: string) => this.call("PATCH", `${this.p(project)}/cycles/${cycle}/`, { end_date: end });
  addToCycle = (project: string, cycle: string, issues: string[]) => this.call("POST", `${this.p(project)}/cycles/${cycle}/cycle-issues/`, { issues });

  /** An issue's moves into each state, from its activity: the rows whose field is `state` carry the
   * state's id (new_identifier), the one it left (old_identifier) and when (created_at). One read an issue; Plane's order is not relied on.
   * Every issue's activity holds at least its creation, so an empty list is a failed read, never "no
   * moves": it throws, as a silent fallback would date every issue by its creation. */
  stateMoves = async (project: string, id: string): Promise<{ to: string; at: string; from: string | null }[]> => {
    const rows = await this.all<{ field?: string | null; new_identifier?: string | null; old_identifier?: string | null; created_at: string }>(`${this.p(project)}/issues/${id}/activities/`);
    if (!rows.length) throw new Error(`plane: the activity of issue ${id} is empty, though it holds at least its creation`);
    // `from` is the state the issue left (old_identifier): the first move's says where the issue began, which no row of its own does.
    return rows.filter((a) => a.field === "state" && a.new_identifier).map((a) => ({ to: a.new_identifier!, at: a.created_at, from: a.old_identifier || null }));
  };

  issues = (project: string, light = false) => this.all<Issue>(`${this.p(project)}/issues/${light ? `?fields=${LIGHT}` : ""}`);
  /** An issue by its key, PRONTO-123. */
  issue = (key: string) => this.call("GET", `${this.ws()}/issues/${key}/`) as Promise<Issue>;
  createIssue = (project: string, fields: NewIssue) => this.call("POST", `${this.p(project)}/issues/`, fields) as Promise<Issue>;
  private updateIssue = (project: string, id: string, fields: Record<string, unknown>) => this.call("PATCH", `${this.p(project)}/issues/${id}/`, fields) as Promise<Issue>;
  moveIssue = (project: string, id: string, state: string) => this.updateIssue(project, id, { state });
  setLabels = (project: string, id: string, labels: string[]) => this.updateIssue(project, id, { labels });
  describe = (project: string, id: string, html: string) => this.updateIssue(project, id, { description_html: html });
  comment = (project: string, id: string, html: string) => this.call("POST", `${this.p(project)}/issues/${id}/comments/`, { comment_html: html });
  comments = async (project: string, id: string): Promise<Comment[]> =>
    (await this.all<{ comment_html?: string; created_at: string }>(`${this.p(project)}/issues/${id}/comments/`)).map((c) => ({ html: c.comment_html ?? "", at: c.created_at }));
  links = (project: string, id: string) => this.all<{ url: string }>(`${this.p(project)}/issues/${id}/links/`);
  link = (project: string, id: string, url: string, title: string) => this.call("POST", `${this.p(project)}/issues/${id}/links/`, { url, title });
}
