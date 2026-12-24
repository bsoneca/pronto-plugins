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
  // The app's pages: its hostname (any port: a preview or a game on another port of the same host), or the origin a srcdoc frame inherits.
  if (location.hostname !== ${JSON.stringify(new URL(origin).hostname)} && globalThis.origin !== ${JSON.stringify(origin)}) return;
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
  // A report is an event from the page that the browser delivers in order with the answer to a later
  // call on the same connection: once this call has answered, every error thrown before it is counted.
  // A page that does not answer within `ms` is "silent" (the runner gives it the minute wedged() gives a page, then treats it as wedged).
  return {
    flush: async (ms = 60_000): Promise<"answered" | "silent"> => {
      if (page.context().browser()?.isConnected() === false) return "silent";
      if (page.isClosed()) return "answered";
      let timer: ReturnType<typeof setTimeout> | undefined;
      const silent = new Promise<"silent">((r) => { timer = setTimeout(() => r("silent"), ms); });
      try { return await Promise.race([page.evaluate(() => 0).then(() => "answered" as const, () => (page.context().browser()?.isConnected() === false ? "silent" as const : "answered" as const)), silent]); }
      finally { clearTimeout(timer); }
    },
  };
}

// The messages an actor declares (`expectPageErrors`): each exact, but the literal {run} is this run's own id (a deliberate throw that names it);
// no wildcard, no pattern. Another run's id does not match.
export const declaredErrors = (declared: string[] | undefined, run: string): string[] => (declared ?? []).map((d) => d.split("{run}").join(run));

// What a run does with the page errors it counted. By default every one fails its scenario. An app may set `pageErrors.reportOnly`
// in its scenarios CUE, a list of at least one open issue key: its thrown errors are then printed with those keys and do not fail.
// Never hidden by it: a declared error that did not come ("missing").
export type PageErrorEntry = { id: string; line: string; kind: "thrown" | "missing" };
export const settlePageErrors = (entries: PageErrorEntry[], reportOnly?: string[]) => {
  const blocks = (e: PageErrorEntry) => !reportOnly || e.kind !== "thrown";
  const blocking = entries.filter(blocks);
  return {
    failedIds: [...new Set(blocking.map((e) => e.id))],
    blocking: blocking.map((e) => e.line),
    printed: entries.length ? `page errors${reportOnly ? ` (report only, not failing: ${reportOnly.join(", ")})` : ""}:\n${entries.map((e) => e.line).join("\n")}` : "",
  };
};

// A failed scenario is run again alone for a flake only when no page error blocks the run: a printed (report-only) error does not stop it.
export const flakeRerunAllowed = (entries: PageErrorEntry[], reportOnly?: string[]) => settlePageErrors(entries, reportOnly).blocking.length === 0;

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

// Whether a declared message is required of a scenario: when a step names it (its text holds the declared text: a `when: {throw: ...}`), only if one of
// those steps ran; when none names it (the page throws it by itself), only if no step of the scenario was skipped, as the one that provokes it may be.
export const declaredRequired = (template: string, steps: { text: string; skipped: boolean }[]): boolean => {
  const named = steps.filter((st) => st.text.includes(template));
  return named.length ? named.some((st) => !st.skipped) : steps.every((st) => !st.skipped);
};
