// What a page threw, seen with or without SES (PRONTO-4724). SES's lockdown listens for `error` and
// `unhandledrejection`, calls preventDefault on both and logs to the console, so Playwright's
// `pageerror` never fires for an app that runs it, and SES logs a rejection only when the page unloads.
// A script that runs before the page's own listens first, in the capture phase: SES's preventDefault
// does not stop other listeners. It keeps the binding and the functions it calls in its own closure,
// so lockdown() and the app cannot take them away.
import type { Page } from "npm:playwright@1.65.1";

// Only on the app's own host (its hostname, any port, and the frames that inherit its origin): a page of another (an embedded frame, a real Stripe page in a `pay` step) handles its own errors, which
// Playwright's `pageerror` still reports, as before. A limit: an app that also opens pages on a second hostname (127.0.0.1 and localhost) is watched on its own only. Only an error event of the window itself: a failed <img>, <script> or <link> fires
// `error` at its element, which the capture phase also sees and `pageerror` never reports.
export const listen = (origin: string) => `(() => {
  // The app's pages: its hostname (any port: a preview or a game on another port of the same host), or the hostname of the origin a srcdoc frame inherits.
  const host = ${JSON.stringify(new URL(origin).hostname)};
  let inherited = ""; try { inherited = new URL(globalThis.origin).hostname; } catch { /* an opaque origin */ }
  if (location.hostname !== host && inherited !== host) return;
  const send = globalThis.__prontoPageError;
  if (typeof send !== "function") return;
  const win = globalThis, add = win.addEventListener.bind(win);
  // What Playwright's pageerror says of a value: an Error's message, a string or number as it is, and a
  // thing without a message by its class ("Object"), whatever its getters do.
  const text = (v) => {
    if (v === null || v === undefined) return String(v);
    if (typeof v === "object" || typeof v === "function") {
      try { if ("message" in v) return String(v.message); } catch { return "Object"; }
      try { return String(v.constructor?.name ?? "Object"); } catch { return "Object"; }
    }
    try { return String(v); } catch { return "Object"; }
  };
  const tell = (message) => { try { send(message); } catch { /* the page is going */ } };
  // An error event with no error behind it is the browser's own notice, which pageerror never says: a
  // ResizeObserver loop, a Worker's error passed up (the worker's own throw reaches pageerror itself).
  // The page's own are a thrown null or undefined ("Uncaught null"). One limit: a script of another
  // origin that throws shows the page only "Script error." (no message, no error), where pageerror
  // without SES has the real message through the devtools; that one is not counted under SES.
  add("error", (ev) => {
    if (ev.target !== win) return;
    if (ev.error !== undefined && ev.error !== null) tell(text(ev.error));
    else { const m = /^Uncaught (null|undefined)$/.exec(ev.message); if (m) tell(m[1]); }
  }, true);
  add("unhandledrejection", (ev) => tell(text(ev.reason)), true);
})();`;

// Reports each error of the page once: Playwright's `pageerror` (a page without SES) and the listener
// above both see an error that SES leaves alone. One error seen by both counts once, and two errors of
// the same message count twice, each side counting its own and the larger count standing.
// A limit, without SES: a thrown value that pageerror and the listener word differently counts twice, under two texts (an Error with an empty
// message, an object with a `message`, an array, a function, a bigint). It fails the scenario either way; no formatter is built for it.
export async function watchPageErrors(page: Page, report: (message: string) => void, origin: string) {
  const native = new Map<string, number>(), listened = new Map<string, number>(), shown = new Map<string, number>();
  const note = (side: Map<string, number>, message: string) => {
    side.set(message, (side.get(message) ?? 0) + 1);
    const n = Math.max(native.get(message) ?? 0, listened.get(message) ?? 0);
    if (n > (shown.get(message) ?? 0)) { shown.set(message, n); report(message); }
  };
  page.on("pageerror", (e) => note(native, e.message));
  await page.exposeFunction("__prontoPageError", (message: string) => note(listened, String(message)));
  await page.addInitScript(listen(origin));
  // A report is an event from the page. The browser delivers it in order with the answer to a later call on the same connection, but an error that the page's
  // own queue has not reached yet (a rejected promise, an async handler, a throw in a 0 ms timer) is reported in a later task than a plain evaluate answers in.
  // So the call waits for one MessageChannel turn (which comes after the tasks queued before it), sleeps 10 ms here in the runner, not in the page (a page that
  // replaces or pauses setTimeout is still answered), and waits for a second turn, which catches an error that a 0 ms timer's own 0 ms timer throws.
  // A turn that the page's own navigation destroys ("Execution context was destroyed", the page began one during the sleep) is asked again, 10 ms apart, until the flush ends (its limit or an answer):
  // a page can reject dozens of turns in a row while it navigates, so a fixed number of tries would still collide with the next `goto`. Any other rejection ends the asking.
  // A page waiting for a slow navigation does not answer until the server does: `open` and `reload`, which flush for 5 s at most, can wait that long, and a final flush
  // whose navigation hangs for a minute, or a page that keeps navigating for ever, is reported as silent at the limit.
  // A limit: a timer set for longer than that wait, or a chain of more timers, can still be missed. A sandboxed page whose scripts are off runs no call at all, and is not flushed.
  // A page that does not answer within `ms` is "silent" (the runner gives it the minute wedged() gives a page, then treats it as wedged).
  return {
    flush: async (ms = 60_000): Promise<"answered" | "silent"> => {
      if (page.context().browser()?.isConnected() === false) return "silent";
      if (page.isClosed()) return "answered";
      let timer: ReturnType<typeof setTimeout> | undefined;
      const turn = () => page.evaluate(() => new Promise<number>((r) => { const ch = new MessageChannel(); ch.port1.onmessage = () => r(0); ch.port2.postMessage(0); }));
      // A turn the page's own navigation destroys is asked again, 10 ms later (no burst of calls), until the limit: a page can reject many turns in a row while it navigates.
      // Any other rejection (a closed or crashed page, a gone browser) ends the asking at once.
      // `over` is set when the flush ends, by its limit or its answer: a rejection that arrives after the limit but before its timer fires is not asked again.
      let over = false;
      const again = (e: unknown): Promise<number> => /Execution context was destroyed/.test(String(e)) && !over
        ? new Promise((r) => setTimeout(r, 10)).then(turn).catch(again) : Promise.reject(e);
      const silent = new Promise<"silent">((r) => { timer = setTimeout(() => r("silent"), ms); });
      try { return await Promise.race([turn().then(() => new Promise((r) => setTimeout(r, 10))).then(turn).catch(again).then(() => "answered" as const, () => (page.context().browser()?.isConnected() === false ? "silent" as const : "answered" as const)), silent]); }
      finally { over = true; clearTimeout(timer); }
    },
  };
}

// The messages an actor declares (`expectPageErrors`): each exact, but the literal {run} is this run's own id (a deliberate throw that names it);
// no wildcard, no pattern. Another run's id does not match.
export const declaredErrors = (declared: string[] | undefined, run: string): string[] => (declared ?? []).map((d) => d.split("{run}").join(run));

// What a run does with the page errors it counted. By default every one fails its scenario. An app may set `pageErrors.reportOnly` in its
// scenarios CUE: a map from an open issue key to the exact message of the page error behind it ({"PRONTO-4815": "Cannot close a closed AudioContext."}).
// A thrown error whose whole message is one of those is printed with its key and does not fail; any other thrown error fails, as does
// a declared error that did not come ("missing"). No pattern: the message is compared whole.
// The runner's output has two blocks. The one that fails is headed exactly `page errors:` (rehearse-plan.ts reads the lines after it as
// failures, to the end of the output), so the block that does not fail is printed first, under another heading.
export type PageErrorEntry = { id: string; line: string; kind: "thrown"; message: string } | { id: string; line: string; kind: "missing" };
export const settlePageErrors = (entries: PageErrorEntry[], reportOnly?: Record<string, string>) => {
  const keyOf = (e: PageErrorEntry) => e.kind === "thrown" ? Object.entries(reportOnly ?? {}).find(([, m]) => m === e.message)?.[0] : undefined;
  const blocking = entries.filter((e) => keyOf(e) === undefined);
  const reported = entries.filter((e) => keyOf(e) !== undefined);
  return {
    failedIds: [...new Set(blocking.map((e) => e.id))],
    blocking: blocking.map((e) => e.line),
    printed: [
      reported.length ? `page errors (report only, not failing):\n${reported.map((e) => `${e.line} [${keyOf(e)}]`).join("\n")}` : "",
      blocking.length ? `page errors:\n${blocking.map((e) => e.line).join("\n")}` : "",
    ].filter(Boolean).join("\n"),
  };
};

// A failed scenario is run again alone for a flake only when no page error blocks the run: a printed (report-only) error does not stop it.
export const flakeRerunAllowed = (entries: PageErrorEntry[], reportOnly?: Record<string, string>) => settlePageErrors(entries, reportOnly).blocking.length === 0;

// What one attempt of a scenario provoked of its declared errors. A Run owns one, and a scenario run again (a throttled wedge) gets a new Run, so
// what an earlier attempt provoked never satisfies a later one. Errors that were thrown and undeclared are counted from every attempt (the runner's own list).
export class AttemptErrors {
  private provoked = new Map<string, Set<string>>();
  provoke(actor: string, message: string) { (this.provoked.get(actor) ?? this.provoked.set(actor, new Set()).get(actor)!).add(message); }
  // The declared errors that did not come, each as an entry. Only of an attempt whose every step passed (`passed`): a scenario that failed first
  // never got to throw what it declares, and its failure is the step's. Not of a page that went silent or crashed (`unknown`), whose errors are
  // unknown. Each declared message is `required` or not, by whether the step that throws it ran (declaredRequired).
  missing(id: string, actors: { key: string; declared: { message: string; required: boolean }[] }[], state: { passed: boolean; unknown: boolean }): PageErrorEntry[] {
    if (!state.passed || state.unknown) return [];
    return actors.flatMap((a) => a.declared.filter((d) => d.required && !this.provoked.get(a.key)?.has(d.message)).map((d) => ({ id, kind: "missing" as const, line: `${id}/${a.key}: the page error it declares did not occur: ${d.message}` })));
  }
}

// Whether a declared message is required of an actor in a scenario. The step that throws it names it in a `throw` field (a `throw` step, or a response's `when: {throw}`,
// also inside `together` and `any`) and is the actor's own (its `by`, or that of the step around it; a step with no `by` counts for everyone): the message is required
// if one of those ran (neither it nor a step around it is in `skipped`, the steps that did not run here: a flag off, another place). When no step names it (the page
// throws it by itself), it is required only if no step at all was skipped, as the one that provokes it may be. Only a `throw` field's own string counts, never other
// text of a step. A `throw` inside `repeat` counts as run even if its `until` already held.
export const declaredRequired = (template: string, steps: unknown[], skipped: Set<object>, actor?: string): boolean => {
  const sites: boolean[] = [];
  const walk = (node: unknown, under: boolean, by?: string) => {
    if (Array.isArray(node)) { for (const x of node) walk(x, under, by); return; }
    if (node === null || typeof node !== "object") return;
    const here = under || skipped.has(node);
    const who = typeof (node as { by?: unknown }).by === "string" ? (node as { by: string }).by : by;
    if ((node as { throw?: unknown }).throw === template && (actor === undefined || who === undefined || who === actor)) sites.push(here);
    for (const v of Object.values(node)) walk(v, here, who);
  };
  for (const st of steps) walk(st, false);
  return sites.length ? sites.some((x) => !x) : skipped.size === 0;
};
