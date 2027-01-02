// What the release hook (hook.ts `released` and `removals`) asks of the board: one app's issues, read once and whole, and the
// few reads that go before a write. In a file of its own beside plane.ts and spec.ts, which are baked into the factory
// controller's image (factory/sandbox/controller/Dockerfile): a change to them needs that image rebuilt and re-pinned.
import type { Board, Issue, Named } from "./board/board.ts";
import { Plane } from "./plane.ts";

/** Runs a call when the hook may make one: `counted` for a board call, which the rate a minute holds too. */
export type Gate = <T>(call: () => Promise<T>, counted?: boolean) => Promise<T>;

/** At most `atOnce` calls run at once and `perMinute` board calls start in any minute, over the whole hook. Two apps' hooks may
 * run at the same moment on one machine with one token: together they take Plane's 8 request slots (plane.ts) and stay under the
 * 300 calls a minute it allows a token (plane.cue, api_key_rate_limit). */
export function gateOf(atOnce = 4, perMinute = 120, now: () => number = Date.now, sleep = (ms: number) => new Promise<void>((ok) => setTimeout(ok, ms))): Gate {
  let busy = 0;
  const waiting: (() => void)[] = [];
  const starts: number[] = [];
  return async (call, counted = false) => {
    // A call that ends hands its place to the first one waiting, so `busy` moves only when nobody waits.
    if (busy >= atOnce) await new Promise<void>((ok) => waiting.push(ok));
    else busy++;
    try {
      while (counted) {
        while (starts.length && now() - starts[0] >= 60_000) starts.shift();
        if (starts.length < perMinute) {
          starts.push(now());
          break;
        }
        await sleep(60_000 - (now() - starts[0]));
      }
      return await call();
    } finally {
      const next = waiting.shift();
      if (next) next();
      else busy--;
    }
  };
}

/** The board with every call through the gate. A call the board makes of itself is part of the one that made it. */
export function gated<B extends Board>(board: B, gate: Gate): B {
  return new Proxy(board, {
    get(t, k) {
      const v = Reflect.get(t, k, t);
      return typeof v === "function" ? (...a: unknown[]) => gate(() => v.apply(t, a), true) : v;
    },
  });
}

/** One app's part of the board. */
export interface AppBoard {
  /** The app's issues, newest first, each with those of its modules that decide a release: the app and the ones in `also`. */
  issues: { issue: Issue; modules: string[] }[];
  /** The app's module, when the board has one. */
  module?: Named;
  /** Which of those modules the issue is in now. The `also` ones are only asked for with `all`. */
  modulesNow(id: string, all: boolean): Promise<string[]>;
  /** The issue with exactly this title in the whole project, whatever its state or module. */
  titled(title: string): Promise<{ id: string; sequence_id: number } | undefined>;
}

/** Every row of one of Plane's lists. A list that changes while its pages are read may skip a row, so the rows must be as many
 * as Plane says there are, each once; else it is read once more, and then given up. A page holds `size` rows: whole issues in 250s, so that
 * a page a busy Plane is slow to answer stays well inside a call's 30 s (plane.ts). */
async function whole<T extends { id: string }>(board: Plane, path: string, size = 250): Promise<T[]> {
  for (let last = false;; last = true) {
    const rows: T[] = [];
    const totals = new Set<number>();
    let cursor = "";
    do {
      const page = await board["call"]("GET", `${path}per_page=${size}${cursor && `&cursor=${encodeURIComponent(cursor)}`}`);
      if (!Array.isArray(page?.results) || typeof page.total_results !== "number" || (page.next_page_results && !page.next_cursor)) throw new Error(`plane GET ${path}: the answer is no page of a list`);
      rows.push(...page.results);
      totals.add(page.total_results);
      cursor = page.next_page_results ? page.next_cursor : "";
    } while (cursor);
    if (totals.size === 1 && totals.has(rows.length) && new Set(rows.map((r) => r.id)).size === rows.length) return rows;
    if (last) throw new Error(`plane GET ${path}: ${rows.length} rows read, ${[...totals].join(" then ")} on the board`);
  }
}

/** The app's part of the board, read whole before it is answered. `also` are the modules that change where an issue ends. */
export async function appBoardOf(b: { board: Board; project: string }, app: string, also: string[]): Promise<AppBoard> {
  const { board, project } = b;
  const others = [...new Set(also)].filter((n) => n !== app);
  // Newest first, as the board lists them: of two flip issues for a flag, removalsDue takes the first.
  const newest = (issues: Issue[]) => issues.sort((x, y) => y.sequence_id - x.sequence_id);
  if (!(board instanceof Plane)) {
    const keep = (names: string[]) => names.filter((n) => n === app || others.includes(n));
    const by = await board.modulesByIssue(project);
    const issues = newest((await board.issues(project)).filter((i) => by.get(i.id)?.includes(app)));
    return {
      issues: issues.map((issue) => ({ issue, modules: keep(by.get(issue.id)!) })),
      module: (await board.modules(project)).find((m) => m.name === app),
      modulesNow: async (id) => keep((await board.modulesByIssue(project)).get(id) ?? []),
      titled: async (title) => (await board.issues(project)).find((i) => i.name === title),
    };
  }
  const root = `/workspaces/${board.workspace}/projects/${project}/modules`;
  const modules = await whole<Named>(board, `${root}/?`);
  const module = modules.find((m) => m.name === app);
  const beside = modules.filter((m) => others.includes(m.name));
  const list = <T extends { id: string }>(m: Named, fields: string) => whole<T>(board, `${root}/${m.id}/module-issues/?fields=${fields}&`, fields === "id" ? 1000 : undefined);
  // The names of the `beside` modules an issue is in.
  const besideOf = async () => {
    const ids = await Promise.all(beside.map(async (m) => new Set((await list(m, "id")).map((r) => r.id))));
    return (id: string) => beside.filter((_, x) => ids[x].has(id)).map((m) => m.name);
  };
  const [rows, names] = await Promise.all([
    module ? list<Issue>(module, "id,name,sequence_id,state,labels,completed_at,updated_at,description_html") : [],
    besideOf(),
  ]);
  // Plane lists a module's issues oldest first: where each one was says which page to ask for again.
  const place = new Map(rows.map((r, x) => [r.id, x]));
  return {
    issues: newest([...rows]).map((issue) => ({ issue, modules: [app, ...names(issue.id)] })),
    module,
    async modulesNow(id, all) {
      const inApp = async () => {
        if (!module) return false;
        // Plane has no read of one issue's modules. Its page of 100 is a tenth of the list's time; the whole list only when it moved off that page.
        const page = await board["call"]("GET", `${root}/${module.id}/module-issues/?fields=id&per_page=100&cursor=100:${Math.floor((place.get(id) ?? 0) / 100)}:0`);
        return (page?.results ?? []).some((r: { id: string }) => r.id === id) || (await list(module, "id")).some((r) => r.id === id);
      };
      const [here, now] = await Promise.all([inApp(), all ? besideOf() : () => []]);
      return [...(here ? [app] : []), ...now(id)];
    },
    async titled(title) {
      const limit = 100;
      const found = (await board["call"]("GET", `/workspaces/${board.workspace}/issues/search/?search=${encodeURIComponent(title)}&project_id=${project}&limit=${limit}`))?.issues;
      // A full answer may have left the one looked for out.
      if (!Array.isArray(found) || found.length >= limit) throw new Error(`plane's search for "${title}" is not a whole answer`);
      return found.find((i) => i.name === title);
    },
  };
}
