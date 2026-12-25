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
const concurrency = () => Number(Deno.env.get("PLANE_CONCURRENCY") ?? "") || 8;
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

/** Takes one of the machine's request slots, or throws when none is free by `deadline`. A token file
 * holds its owner's nonce and is older than the call's own timeout (+ 5 s) only when its process was
 * killed: it is then moved aside (a rename, which one process wins) and the slot taken. */
async function takeToken(dir: string, deadline: number): Promise<{ path: string; nonce: string }> {
  await Deno.mkdir(dir, { recursive: true });
  const nonce = crypto.randomUUID();
  for (;;) {
    for (let i = 0; i < concurrency(); i++) {
      const path = `${dir}/call-${i}`;
      try {
        const f = await Deno.open(path, { write: true, createNew: true });
        await f.write(new TextEncoder().encode(nonce));
        f.close();
        return { path, nonce };
      } catch (e) {
        if (!(e instanceof Deno.errors.AlreadyExists)) throw e;
        try {
          if (Date.now() - ((await Deno.stat(path)).mtime?.getTime() ?? Date.now()) > timeoutMs() + 5000) {
            await Deno.rename(path, `${path}.stale-${nonce}`);
            await Deno.remove(`${path}.stale-${nonce}`);
          }
        } catch { /* released or taken over by another process meanwhile */ }
      }
    }
    if (Date.now() >= deadline) throw new Error(`plane: no request slot free in ${timeoutMs() / 1000} s (${concurrency()} in flight on this machine, ${dir})`);
    await sleep(50 + Math.random() * 100);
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
  if (!ms) return;
  const open = await downUntil(dir);
  await Deno.writeTextFile(`${dir}/down-until`, String(Math.max(now + ms, Number.isFinite(open) ? open! : 0))).catch(() => {});
}

/** Whether a 404's body is Plane's answer for a thing that is not there: its own text for a missing issue, or the framework's "Not found."
 * (read from the real board: `{"error": "The requested resource does not exist."}`). Another JSON error is not: an unknown route answers
 * `{"error": "Page not found."}`, which means the address is wrong, never that the issue is missing. */
function planeError(text: string): boolean {
  try {
    const j = JSON.parse(text);
    return !!j && typeof j === "object" && (j.error === "The requested resource does not exist." || j.detail === "Not found.");
  } catch {
    return false;
  }
}

export class Plane implements Board {
  constructor(readonly origin: string, readonly workspace: string, private readonly token: string) {}

  // deno-lint-ignore no-explicit-any
  private async call(method: string, path: string, body?: unknown): Promise<any> {
    const url = path.startsWith("http") ? path : `${this.origin}/api/v1${path}`;
    const dir = callsDir();
    for (let attempt = 0; ; attempt++) {
      // The breaker is read before a call is first made, never between its retries (they are already
      // backing off), and it expires on its own.
      if (attempt === 0) {
        const until = await downUntil(dir);
        if (until !== null && breakerOpen(until, Date.now())) throw new Error(`plane unavailable until ${brt(until)} BRT (${method} ${path})`);
      }
      // Waiting for a slot has its own timeout; the fetch gets the whole of PLANE_TIMEOUT_MS once it holds one,
      // so a busy machine never reads as a slow Plane (and never trips the breaker).
      const token = await takeToken(dir, Date.now() + timeoutMs());
      // Each call waits PLANE_TIMEOUT_MS at most (30 s): one that never answers held a verb for ever
      // (PRONTO-341). flow.js askAgain says which failures are asked again: a 429 (Plane limits a
      // token's calls a minute, env.api_key_rate_limit), and a timeout, a lost connection or a 5xx of
      // a call that is the same twice; never a POST that may have been made.
      let failure: number | "timeout" | "network";
      let text = "";
      let ok = false;
      let retryAfter: number | null = null;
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
      } finally {
        await giveToken(token);
      }
      await tripBreaker(dir, failure, retryAfter);
      if (ok) {
        if (!text) return null;
        try {
          return JSON.parse(text);
        } catch {
          throw new Error(`${method} ${path}: bad JSON (${failure})`);
        }
      }
      let wait = retryVerdict(method, failure, attempt, retriesSpent, retryBudget());
      wait = wait === null ? null : wait * (0.5 + Math.random() / 2); // jitter, so processes that failed together do not ask together
      // A 429 of a read says how long to wait: wait it out (at most 2 minutes), not a guess.
      if (wait !== null && failure === 429 && method === "GET" && retryAfter) wait = Math.min(retryAfter, 120_000);
      // `status` is the HTTP status; `missing` says Plane itself answered 404 for a thing that is not there (planeError), so a caller
      // tells "the thing is not there" from a proxy's 404 page or a board that did not answer.
      if (wait === null) throw Object.assign(new Error(`plane ${method} ${path}: ${failure} ${text.slice(0, 300)}${retriesSpent >= retryBudget() ? ` (retry budget of ${retryBudget()} spent)` : ""}`), { status: failure, missing: failure === 404 && planeError(text) });
      retriesSpent++;
      await sleep(wait);
    }
  }

  /** Every page of a list. */
  private async all<T>(path: string): Promise<T[]> {
    const out: T[] = [];
    let cursor = "";
    for (;;) {
      const sep = path.includes("?") ? "&" : "?";
      const page = await this.call("GET", `${path}${sep}per_page=100${cursor ? `&cursor=${encodeURIComponent(cursor)}` : ""}`);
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
