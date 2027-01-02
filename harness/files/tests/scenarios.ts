// The online acceptance's runner: the scenarios of tests/scenarios/*.cue (their schema says what
// each step does), run against the app at APP_URL, else the first argument. Scenarios run side by
// side, at most `parallel` at once (`deployedParallel` against a deployed app), each to its end
// whatever the others answer; a scenario stops at its first failing step. SHOTS, when set, keeps a
// screenshot of each `shot` step and of every page when a step fails; SLOW, when set, slows every
// page as a preview's are (tests/slow.ts). Run by the integrate verb (program.cue, check "online")
// and verify@gcp.
//
// Every pronto app's copy is the same (pronto-plugins' harness). What is the app's own is its:
//   - tests/scenarios/*.cue: its scenarios, and the facts the runner reads beside them (schema.cue
//     names each with its default: the screen and locale its actors read the app on, its messages,
//     how a page is waited for, the sources the selection judges by bytes, the stack's database, the
//     tester's sign-in, and the app's own step kinds, `#Gestures`);
//   - tests/scenarios/app.ts, when it has one: what its own step kinds do, and the few moments the
//     app adds to (a browser's first script, a page's load, a sign-up, a payment, a failure's
//     report). Its default export is a `Hooks`; it imports nothing of this file but its types.
/// <reference lib="deno.ns" />
/// <reference lib="dom" />
/// <reference lib="dom.iterable" />
import { onlySelection, select, sha } from "./scenarios/select.ts";
import { devices, request, type APIRequestContext, type BrowserContext, type CDPSession, type Locator, type Page, type Route } from "npm:playwright@1.65.1";
import { launch as launchBrowser } from "./browser.ts";
import { gate, slow, slowCpu, slowDown } from "./slow.ts";
import { early } from "./scenarios/early.ts";
import { databaseRefusal, flagsAllAbsent, ofrepAbsent, ofrepFlag, openHref, placeOf, psqlEnv, sentOf, stepGate, type Gated } from "./scenarios/gate.ts";
import { fileFlake as file, readRestarts, readSwap, restartsSince, loadWaits, ownLoadWait, readLoad, stepLimit, type Failure, type Restart } from "./scenarios/flakes.ts";
import { AttemptErrors, declaredErrors, declaredRequired, flakeRerunAllowed, settlePageErrors, watchPageErrors, type PageErrorEntry } from "./scenarios/pageerrors.ts";
import { closing, lanesWithin, runShared, settleRun, writeVerdict } from "./scenarios/verdict.ts";
import { flakeCandidates, gapHonoured, gapOutcome, splitFailures } from "./scenarios/gap.ts";
import { gpuOutcome, gpuPolicy, PROBE, type GL } from "./scenarios/gpu.ts";
import { personStrip, signUp, stackTarget } from "./scenarios/stack.ts";
import { loadScenarios, type ActorDef, type Scenario, type Step } from "./scenarios/load.ts";
import { whenSession } from "./scenarios/session.ts";
import { typeMisses } from "./scenarios/answer.ts";
import { blockedHolds, refuse, type Refused } from "./scenarios/blocked.ts";
import { follow } from "./scenarios/redirect.ts";

// A verdict left by an earlier run is removed before anything that can fail, so a run that dies early leaves no stale green one.
const verdictFile = Deno.env.get("SCENARIOS_VERDICT");
// One that cannot be removed is no verdict either (exit 3, as an unwritten one below), never a failed check.
if (verdictFile) try { Deno.removeSync(verdictFile); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) { console.error(`scenarios: the old verdict ${verdictFile} could not be removed: ${e}`); Deno.exit(3); } }
const URL_ = Deno.env.get("APP_URL") ?? Deno.args[0];
if (!URL_) throw new Error("APP_URL or an argument names the app");
const SHOTS = Deno.env.get("SHOTS");
if (SHOTS) await Deno.mkdir(SHOTS, { recursive: true });
const here = (p: string) => new URL(p, import.meta.url);
const appName = decodeURIComponent(here("..").pathname.replace(/\/$/, "").split("/").at(-1)!);

// The scenarios, as CUE exports them.
export type { Step };
const dir = here("./scenarios/").pathname;
const spec = await loadScenarios(dir);

// The app's own: its step kinds and the moments it adds to (tests/scenarios/app.ts), when it has any.
export type Hooks = {
  // An actor's browser, before its first page: init scripts the app's pages read (a stand-in for a
  // phone's contact picker, a setting of the page's own).
  context?: (ctx: BrowserContext, def: ActorDef) => Promise<void>;
  // A tab just opened, its listeners set: what the app keeps of it for a failure's report.
  tab?: (run: Run, a: Actor) => void;
  // A page loaded (open, reload, revisit, a payment's return): instead of the runner's own wait.
  loaded?: (run: Run, p: Page) => Promise<void>;
  // After the terminal's passkey sign-up made an account (`signUp`): instead of a load's wait.
  signedUp?: (run: Run, a: Actor) => Promise<unknown>;
  // A local stack is up and about to run its first scenario: the rows an app's tests need that no initdb step gives it (test fixtures). Called once, only
  // when scenarios are about to run against this machine's own stack (localhost, 127.0.0.1 or [::1], under tests/slot.ts or SAYT_PLATFORM=local) and
  // never on production or a deployed app; given that stack's address, which is the only database it may write to. It must be idempotent, since a
  // stack that is run again is given its rows again. A throw fails the run (the browser is closed first).
  stackReady?: (target: { url: string; host: string }) => Promise<void>;
  // Back from a checkout (`pay`), once loaded.
  paid?: (run: Run, a: Actor) => Promise<unknown>;
  // The app's own step kinds (schema.cue's `#Gestures`), by kind.
  steps?: Record<string, (run: Run, st: Step, a: Actor) => Promise<unknown>>;
  // What a failure says of an actor's page besides the runner's own lines.
  report?: (run: Run, a: Actor) => Promise<string[]>;
  // Whether a scenario draws something only a GPU draws in time (an app's own judgement; none: never).
  needsGpu?: (s: Scenario) => boolean;
};
const hooksFile = here("./scenarios/app.ts");
const hooks: Hooks = (await Deno.stat(hooksFile).catch(() => null)) ? (await import(hooksFile.href)).default : {};

// Production is never a place for a scenario that is not marked `production` (the schema holds those to
// one actor at most, who reads anonymously with GET requests, and writes and buys nothing): where
// FLAGS_TESTER is set, or APP_URL is flags_spec.cue's flagsLive.url, every scenario run must be one. Read
// from the file, not exported, since CUE takes the app's whole package half a minute to load. An app with
// no flags_spec.cue, or one whose flags are released nowhere (no `flagsLive`, prontoweeper's), has no such address.
const flagsSpec = await Deno.readTextFile(here("../flags_spec.cue")).catch(() => null);
const liveUrl = flagsSpec?.match(/^flagsLive: url: "(https:\/\/[^"]+)"/m)?.[1];
if (flagsSpec !== null && /^flagsLive:/m.test(flagsSpec) && !liveUrl) throw new Error("flags_spec.cue names no flagsLive.url");
const TESTER = Deno.env.get("FLAGS_TESTER");
const onProduction = !!TESTER || (!!liveUrl && new URL(URL_).hostname === new URL(liveUrl).hostname);
// The texts a `msg` names, when the app has the file (an app whose texts are its spec's has none).
const messages = JSON.parse(await Deno.readTextFile(here("../" + spec.messages)).catch(() => "{}")) as Record<string, string>;

// The tester's sign-ins, one at a time across the scenarios this run holds side by side, and the passkey
// counter the last one imported (the signIn step).
let testerCount = 0;
// The counter's clock, in tenths of a second: a run's sign-ins (two counts each, each taking more than 0.2 s)
// never pass it, so the next run, however soon, starts above the last count the server saw. Seconds did
// not hold: fifteen sign-ins used thirty counts in ten seconds, and a run started within the half minute
// after was refused. It starts above every count the seconds clock gave (1.79e9 by 2026-11-09) and stays
// under a counter's 2^32 until 2034.
const testerClock = () => 1_800_000_000 + Math.floor((Date.now() - Date.UTC(2026, 10, 10)) / 100);
let testerQueue: Promise<void> = Promise.resolve();
const testerTurn = (): Promise<() => void> => {
  let release!: () => void;
  const mine = new Promise<void>((r) => { release = r; });
  const turn = testerQueue.then(() => release);
  testerQueue = testerQueue.then(() => mine);
  return turn;
};

const launch = () => launchBrowser({
  ...(Deno.env.get("CHANNEL") ? { channel: Deno.env.get("CHANNEL") } : {}),
  // Muted: a run never plays a sound on the machine it runs on.
  args: ["--ignore-certificate-errors", "--mute-audio", "--use-gl=angle", "--enable-unsafe-swiftshader"],
});
// One browser for every scenario. A wedge can take it down with it (the rehearsal of 2026-11-08
// 14:26 BRT, PRONTO-32): the scenario run again for its wedge then found it closed and failed at its
// first step. So an actor's context is opened in a browser that is still there, launched anew if not.
let browser = await launch();
let relaunching: Promise<unknown> | null = null;
async function liveBrowser() {
  while (!browser.isConnected()) {
    relaunching ??= launch().then((b) => { browser = b; }).finally(() => { relaunching = null; });
    await relaunching;
  }
  return browser;
}
const anon: APIRequestContext = await request.newContext({ ignoreHTTPSErrors: true });
const pageErrorEntries: PageErrorEntry[] = [];
// The scenarios whose page threw: failed in the verdict, whatever their steps did (pageErrorEntries, settled at the end by pageerrors.ts).
// pageErrorEntries holds the thrown errors of every attempt of every scenario; what an attempt provoked of its declared errors is on its Run (AttemptErrors).

// A flag (flags_spec.cue) as the door answers it, asked once and held: a step marked with one runs
// only where that flag is on. A flag the door says is off, disabled or not there (ofrepFlag, scenarios/gate.ts)
// is off, but a run at hand whose every flag was not there fails at its end, and elsewhere warns (flagsAllAbsent: the door has no flags loaded); a door whose flags do not answer (a 5xx, a body that is no JSON) is a failure, never a reason to skip.
// As the tester when there is one (FLAGS_TESTER): a flip's canary turns a flag on for the tester alone.
const flags = new Map<string, Promise<boolean>>();
// The flags this run asked the door for, and those it answered FLAG_NOT_FOUND for (flagsAllAbsent, settled at the end).
const flagsAsked = new Set<string>(), flagsAbsent = new Set<string>();
// Whether a step was skipped for a flag the door did not have (`flag` or `with`, never `unless`, whose steps run where a flag is off). A flag only a
// server has (client: false: the door's selector never serves it) answers FLAG_NOT_FOUND on a loaded server, and a run that asks for nothing else
// skipped nothing for it: only a skipped step shows a flag server with no flags.
let flagsHid = false;
// The door names flagd's account from the verified session alone (a Bearer token, its /auth/door), never from a
// targetingKey in the body: the tester is asked for with the tester's own token, and not kept, since a page
// signed out and signed in reads two values.
async function ofrepAsk(name: string, token?: string): Promise<boolean> {
  const res = await anon.fetch(new URL(`/ofrep/v1/evaluate/flags/${name}`, URL_).href, { method: "POST", headers: { "content-type": "application/json", ...(token ? { authorization: `Bearer ${token}` } : {}) }, data: JSON.stringify({ context: {} }), failOnStatusCode: false });
  const body = await res.json().catch(() => null);
  flagsAsked.add(name);
  if (ofrepAbsent(res.status(), body)) flagsAbsent.add(name);
  try { return ofrepFlag(res.status(), body); } catch (e) { throw new Error(`the flags did not answer at ${URL_}/ofrep/: ${name} is ${(e as Error).message}`); }
}
function flagOn(name: string): Promise<boolean> {
  let asked = flags.get(name);
  if (!asked) { asked = ofrepAsk(name); flags.set(name, asked); }
  return asked;
}

export type Actor = { key: string; name: string; def: ActorDef; ctx: BrowserContext; page: Page; cdp: CDPSession; auth: string; consoles: string[]; trail: string[]; asked: string[]; blocked: Refused[]; hot: boolean; releases: Map<string, () => void>; data: Record<string, any> };
// A screen navigation's time (Actor.data.navs: one entry each when it ends; Actor.data.navUnder: the one still under way, its start and address), against the bound the terminal puts on one
// that is not a document's first (15 s). The report is of a slowed run, on a pass and on a failure: the longest of each page by address, and a navigation under way when the scenario failed.
type Nav = { path: string; ms: number; first: boolean };
const NAVIGATION_BOUND_S = 15;
function navigationReport(actors: Iterable<Actor>, failedAt?: number): string[] {
  const out: string[] = [];
  for (const a of actors) {
    const longest = new Map<string, number>();
    for (const n of (a.data.navs ?? []) as Nav[]) if (!n.first) longest.set(n.path, Math.max(longest.get(n.path) ?? 0, n.ms));
    for (const [path, ms] of longest) { const left = NAVIGATION_BOUND_S - ms / 1000; out.push(`navigation ${a.key} ${path}: ${(ms / 1000).toFixed(1)} s, ${left >= 0 ? `${left.toFixed(1)} s under` : `${(-left).toFixed(1)} s over`} the ${NAVIGATION_BOUND_S} s bound`); }
    const under = a.data.navUnder as { at: number; path: string } | null | undefined;
    if (under && failedAt !== undefined && under.at <= failedAt && !a.page.isClosed()) { // one that began after the failure, or on a page that has closed, is not under way at it
      const s = (failedAt - under.at) / 1000; out.push(`navigation ${a.key} ${under.path}: under way for ${s.toFixed(1)} s, ${s >= NAVIGATION_BOUND_S ? "past" : "short of"} the ${NAVIGATION_BOUND_S} s bound`); }
  }
  return out;
}
export const sleep = (s: number) => new Promise<void>((r) => setTimeout(r, s * 1000));
// A non-finite number would stringify as null: a value holding one equals nothing.
const finiteJson = (v: unknown) => { let bad = false; const j = JSON.stringify(v, (_, x) => { if (typeof x === "number" && !Number.isFinite(x)) bad = true; return x; }); return bad ? null : j; };
export const same = (a: unknown, b: unknown) => { const x = finiteJson(a), y = finiteJson(b); return x !== null && y !== null && x === y; };
// Every value of `want` is in `got` (an array's every element, when `want` is a one-element array).
function holds(got: any, want: any): boolean {
  if (Array.isArray(want)) {
    if (!Array.isArray(got)) return false;
    if (want.length === 1) return got.length > 0 && got.every((g) => holds(g, want[0]));
    return want.length === got.length && want.every((w, i) => holds(got[i], w));
  }
  if (want && typeof want === "object") return !!got && typeof got === "object" && Object.entries(want).every(([k, v]) => holds(got[k], v));
  return got === want;
}
// The expectations: a step that only reads what a page shows.
const expectations = ["see", "hidden", "attached", "never", "asked", "blocked", "count", "text", "value", "attr", "attrs", "address", "image", "layout", "inView"];
// The gestures a person makes on a page the shell has taken over (`loaded.adopted`): each waits for it first.
const gestures = ["click", "trigger", "drag", "check", "press", "fill", "select", "upload", "submit", "keep", "signUp", "signIn"];

export class Run {
  actors = new Map<string, Actor>();
  // `{host}`: the host the run reaches the app at (a stack at hand's own, where a listing names it).
  vars = new Map<string, string>([["host", new URL(URL_).hostname]]);
  // The flags whose steps this scenario skipped, named in its verdict.
  skipped = new Set<string>();
  // The flags on here whose `unless` steps (the app as it is with the flag off) this scenario skipped.
  onHere = new Set<string>();
  // {run}: one fresh id for the whole run, so its rows are told apart from another run's.
  id = crypto.randomUUID();
  // A production page that signs in as no one reads only (PRONTO-419): its browser aborts every request that writes, and a
  // refused call of the app's own /auth/ or /crud/ fails the scenario, since a page that needs a write to show its feature is no read.
  // Held at hand too, so the gate finds a page that writes before a flip does.
  get readOnly() { return this.s.production === true && !this.s.steps.some((x) => "signIn" in x); }
  wrote() { return `the page wrote, which a production scenario that signs in as no one never does: ${[...new Set(this.refused)].join(", ")} was aborted`; }
  refused: string[] = [];
  // The app's address, and whether it is production: for the app's own steps.
  readonly url = URL_;
  readonly onProduction = onProduction;
  // Set when a page stops answering for a minute. Slowed, it is a fault of the browser's CPU throttling
  // (see tests/slow.ts), which the runner runs the scenario again for; unthrottled, it is the app's (a
  // loop on its main thread), and the scenario fails. Either way it is never asked anything again: a
  // call to a page that does not answer waits for ever, even once its renderer crashed (PRONTO-738).
  stuck = "";
  // The actors whose pages stopped answering.
  silent = new Set<string>();
  // What this attempt provoked of its declared page errors, and each page's flush of the reports in flight (scenarios/pageerrors.ts).
  readonly provoked = new AttemptErrors();
  readonly flushes = new Map<Page, { flush: (ms?: number) => Promise<"answered" | "silent">; key: string }>();
  // The steps that did not run here (a flag off, another place), as objects: a declared error is required only if its own step, the actor's, ran (pageerrors.ts declaredRequired).
  readonly skippedSteps = new Set<object>();
  // The declared errors that did not come, set once every step passed; the runner counts the last attempt's.
  missingErrors: PageErrorEntry[] = [];
  // Where a silent page's main thread was when paused: its top frames, innermost first. Bounded, as
  // everything asked of a silent page is: a renderer that does not pause in 15 s says so.
  // A silent page that paused with frames is a loop in the app's own code, never a throttling wedge (which has no JS
  // to pause): such a run is not run again.
  looped = false;
  async busyAt(a: Actor): Promise<string[]> {
    type Frame = { functionName: string; url: string; location: { lineNumber: number; columnNumber: number } };
    const paused = new Promise<string[]>((r) => a.cdp.once("Debugger.paused", (e) => {
      a.cdp.send("Debugger.resume").catch(() => {});
      r((e.callFrames as Frame[]).slice(0, 8).map((f) => `${f.functionName || "(anonymous)"} ${f.url || "(inline)"}:${f.location.lineNumber + 1}:${f.location.columnNumber + 1}`));
    }));
    const where = (async () => { await a.cdp.send("Debugger.pause"); const frames = await paused; if (frames.length) this.looped = true; return frames; })();
    return await Promise.race([where, sleep(15).then(() => ["it did not pause in 15 s"])]).catch((e) => [`not paused: ${(e as Error).message.split("\n")[0]}`]);
  }
  // Something asked for a failure's report, bounded: one that does not answer in 15 s is said in the report and the
  // actor asked nothing more for it. Only the minute-long checks (the watch, wedged()) call a page silent: what the
  // report asks may wait on the server too (an app's hooks.report), and a slow server is no loop of the page's.
  unanswered = new Set<string>();
  async asked<T>(a: Actor, call: () => Promise<T>, otherwise: T): Promise<T> {
    if (this.silent.has(a.key) || this.unanswered.has(a.key)) return otherwise;
    const r = await Promise.race([call().catch(() => otherwise), sleep(15).then(() => this)]);
    if (r !== this) return r as T;
    this.unanswered.add(a.key);
    return otherwise;
  }
  // A page's renderer crashed: its pending calls are never answered (Playwright 1.61 leaves them unrejected), so it is
  // silent at once, and a step waiting on it fails now (`crashed`, below).
  crashed: (a: Actor) => void = () => {};
  // Set once any of its pages' renderer crashed: never a throttling wedge, so never run again.
  crash = false;
  beat: ReturnType<typeof setInterval> | undefined;
  // Each actor's probes missed in a row (the watch's).
  missed = new Map<string, number>();
  stalled: Promise<never>;
  // Slowed as the rehearsal slows it (SLOW named: every scenario), or, in the local gate, only a scenario marked `slow`.
  readonly slowed: boolean;
  // What the host and the scenarios beside it were at the failure (flakes.ts Failure), taken where it failed, for the flake filed if it passes alone.
  failure?: Failure;
  // The seconds the step that ran last was given (flakes.ts stepLimit; a fixed wait inside a step sets its own), which the failure's report names beside the time it took.
  limit: number | string = 30;
  // `beside` says who else is running when it is asked (runShared).
  constructor(readonly s: Scenario, readonly beside: () => string[] = () => []) {
    this.slowed = !!slow && (!gate || !!s.slow);
    this.stalled = new Promise<never>((_, reject) => {
      this.crashed = (a) => { this.crash = true; this.silent.add(a.key); this.stuck ||= `${a.key}'s page crashed`; clearInterval(this.beat); reject(new Error(this.stuck)); };
      this.beat = setInterval(async () => {
        for (const a of this.actors.values()) {
          if (this.silent.has(a.key)) continue;
          const up = await Promise.race([a.page.evaluate(() => true).catch(() => true), sleep(15).then(() => false)]);
          this.missed.set(a.key, up ? 0 : (this.missed.get(a.key) ?? 0) + 1);
          if ((this.missed.get(a.key) ?? 0) >= 4) { this.silent.add(a.key); this.stuck = `${a.key}'s page has not answered for a minute`; clearInterval(this.beat); reject(new Error(this.stuck)); return; }
        }
      }, 15000);
    });
    this.stalled.catch(() => {});
  }
  // A step that failed may have lost its race to the watch above: a page that stopped answering
  // within the step's own timeout (a click's 30 s, a check's 60 s) fails the step before the minute
  // is up. Asked again for that minute, a page that never answers is silent; one that answers failed
  // the step itself.
  // Asks a page for the reports in flight (an answer comes after every report sent before it). A page that does not answer in the minute wedged()
  // gives it is silent, and follows the stuck path: a throttled one is run again, an unthrottled one fails, never a pass on errors unknown.
  async flushPage(p: Page) {
    const w = this.flushes.get(p);
    if (!w || this.silent.has(w.key)) return;
    if (await w.flush(60_000) === "silent") { this.silent.add(w.key); this.stuck ||= `${w.key}'s page has not answered for a minute`; }
  }
  // Every actor not yet silent is asked, even once one is: two pages in one game can loop together.
  async wedged(): Promise<string> {
    for (const a of this.actors.values()) {
      if (this.silent.has(a.key)) continue;
      let up = false;
      for (let n = 0; n < 4 && !up; n++) up = await Promise.race([a.page.evaluate(() => true).catch(() => true), sleep(15).then(() => false)]);
      if (!up) { this.silent.add(a.key); this.stuck ||= `${a.key}'s page has not answered for a minute`; }
    }
    return this.stuck;
  }

  // What a read-only production page may send: reads, and a flag's anonymous evaluation (#OfrepEvaluation). Any other request is aborted
  // and logged; the app's own /auth/ and /crud/ among them fail the scenario, and a beacon (analytics, errors, any other path or origin) is aborted and ignored.
  async guard(route: Route) {
    const r = route.request(), u = new URL(r.url()), own = u.origin === new URL(URL_).origin;
    // A page of another origin is never shown to a read-only scenario, however it was reached (a redirect, a link): its text would be in the report.
    if (r.isNavigationRequest() && r.resourceType() === "document" && !own) {
      console.log(`  ${this.s.id}: aborted navigation to ${u.origin}${u.pathname}`);
      this.refused.push(`NAVIGATE ${u.origin}${u.pathname}`);
      return route.abort("blockedbyclient").catch(() => {});
    }
    const sent = sentOf(r.method(), own, u.pathname, u.search, r.postData());
    if (sent === "pass") return route.continue().catch(() => {});
    console.log(`  ${this.s.id}: aborted ${r.method()} ${u.origin}${u.pathname}`);
    if (sent === "refuse") this.refused.push(`${r.method()} ${u.pathname}`);
    await route.abort("blockedbyclient").catch(() => {});
  }

  async actor(key: string): Promise<Actor> {
    const known = this.actors.get(key);
    if (known) return known;
    const def = this.s.actors[key];
    if (!def) throw new Error(`no actor ${key}`);
    // The screen it reads the app on (its `device`, else the app's `screen`): a viewport, or a phone Playwright knows by name.
    const screen = def.device ? spec.screens?.[def.device] : spec.screen;
    if (!screen) throw new Error(`${key}'s device ${def.device} is none of the app's screens`);
    const shape = screen.device ? devices[screen.device] : { viewport: screen.viewport };
    if (!shape) throw new Error(`Playwright knows no device ${screen.device}`);
    // A read-only production page starts with nothing (a fresh context carries no cookie or storage) and no service worker, which could serve a shell cached by another visit.
    const ctx = await (await liveBrowser()).newContext({ ignoreHTTPSErrors: true, ...shape, locale: def.locale ?? spec.locale, ...(this.readOnly ? { serviceWorkers: "block" as const } : {}) });
    await hooks.context?.(ctx, def);
    // Registered after the app's own routes, which Playwright asks last-registered first, so none of them answers a write before the guard sees it.
    if (this.readOnly) {
      await ctx.route("**/*", (route) => this.guard(route));
      await ctx.routeWebSocket(/.*/, (ws) => { this.refused.push(`WS ${new URL(ws.url()).pathname}`); void ws.close(); });
    }
    const a: Actor = { key, name: def.name, def, ctx, page: null as unknown as Page, cdp: null as unknown as CDPSession, auth: "", consoles: [], trail: [], asked: [], blocked: [], hot: false, releases: new Map(), data: {} };
    await this.tab(a);
    this.actors.set(key, a);
    return a;
  }
  // The actor's tab: a page of its browser, watched, with its authenticator and its pace. A new one
  // (`revisit`) keeps what the browser keeps (its storage, its cookies) and nothing of the tab's own.
  async tab(a: Actor) {
    const key = a.key, page = await a.ctx.newPage();
    const cdp = await a.ctx.newCDPSession(page);
    a.page = page;
    a.cdp = cdp;
    // The debugger, on with its breakpoints off (a `debugger;` in the app never stops it), so a page that
    // stops answering can be paused and say where its main thread is (busyAt). Enabled later, it waits
    // behind the busy thread like any call; only `pause` interrupts a running loop (PRONTO-738).
    await cdp.send("Debugger.enable");
    await cdp.send("Debugger.setBreakpointsActive", { active: false });
    page.on("crash", () => this.crashed(a));
    // What this tab asked for (`never`): a new tab starts with nothing asked.
    a.asked = [];
    a.blocked = [];
    // Every address the page asked for, for a step that says one was never asked (`never`), and, of the app's,
    // for the diff selection (scenarios/select.ts): an electric shape by its table.
    page.on("request", (r) => { const u = new URL(r.url()); a.asked.push(u.pathname); if (u.origin === new URL(URL_).origin) selection.observe(this.s.id, r.method(), u.pathname + (u.pathname.startsWith("/electric/") && u.searchParams.get("table") ? `?table=${u.searchParams.get("table")}` : "")); });
    // The bytes of each static asset it loads, for the diff selection (scenarios/select.ts).
    page.on("response", async (r) => {
      const u = new URL(r.url());
      // Not a user's picture (/img/) nor a ranged answer (a 206: media, whose bytes the diff does not judge).
      if (r.request().method() !== "GET" || u.origin !== new URL(URL_).origin || u.pathname.startsWith("/img/") || r.status() === 206) return;
      // An answer that is not a 200, or a body that cannot be read, is recorded as that, so adding the
      // missing file later reruns the scenario that did without it.
      const body = r.status() === 200 ? await r.body().catch(() => null) : null;
      selection.observe(this.s.id, "GET", u.pathname, r.status() !== 200 ? `status ${r.status()}` : body ? sha(body) : "unreadable");
    });
    // What the page did, each line at its UTC time (the cloud's request logs are in UTC): its loads, its
    // requests to the app (not the assets) and how each ended, so a failure shows whether a write left the
    // page, was refused, or the page was replaced under it (PRONTO-59).
    const mark = (line: string) => { a.trail.push(`${key} ${new Date().toISOString().slice(11, 23)} ${line}`); if (a.trail.length > 80) a.trail.shift(); };
    const call = (s: string) => { const u = new URL(s); return /\/_immutable|\/omnishell\/|\.(css|js|html|json|woff2?|png|svg)$/.test(u.pathname) || /live=true/.test(u.search) ? null : u.pathname + u.search.slice(0, 80); };
    page.on("framenavigated", (f) => { if (f === page.mainFrame()) mark(`loaded ${new URL(f.url()).pathname}${new URL(f.url()).search.slice(0, 60)}`); });
    page.on("request", (r) => { const u = call(r.url()); if (u) mark(`asked ${r.method()} ${u}`); });
    page.on("response", (r) => { const u = call(r.url()); if (u) mark(`answered ${r.status()} ${r.request().method()} ${u}`); });
    page.on("requestfailed", (r) => { const u = call(r.url()); if (u) mark(`failed ${r.method()} ${u}: ${r.failure()?.errorText ?? "?"}`); });
    // An error this actor's scenario provokes on purpose is declared on the actor (`expectPageErrors`, its full message): it is not a failure, and not seeing it is.
    const declared = declaredErrors(a.def.expectPageErrors, this.id);
    const watch = await watchPageErrors(page, (message) => {
      if (declared.includes(message)) { this.provoked.provoke(key, message); return; }
      pageErrorEntries.push({ id: this.s.id, kind: "thrown", message, line: `${this.s.id}/${key}: ${message}` });
    }, new URL(URL_).origin);
    this.flushes.set(page, { flush: watch.flush, key });
    page.on("console", (m) => { a.consoles.push(`${key} ${m.type()}: ${m.text()}`); if (a.consoles.length > 60) a.consoles.shift(); });
    // How long each screen navigation takes, from the terminal's `data-navigating` on the root to its screen being presented, for a slowed run only (any other page gets no hook). A document's
    // first load has no bound (initial hydration); a navigation that starts before it has ended replaces it, and so does a later one that starts before the last has ended: each reads its own time. A long one
    // is no timeout when it follows an in-place sign-up or sign-out (the terminal sets no bound then) or a redirect while the page boots with no served screen. Frames are left out: the top page's attribute is the terminal's.
    a.data.navUnder = null; // a new tab or a reload starts with nothing under way
    if (this.slowed) {
      await page.exposeFunction("__navBegan", (path: string, first: boolean) => { a.data.navUnder = first ? null : { at: Date.now(), path }; });
      await page.exposeFunction("__navTook", (path: string, ms: number, first: boolean) => { a.data.navUnder = null; ((a.data.navs ??= []) as Nav[]).push({ path, ms: Math.round(ms), first }); });
      await page.addInitScript(() => {
        if (window !== window.top) return;
        const w = window as unknown as { __navBegan?: (p: string, f: boolean) => void; __navTook?: (p: string, m: number, f: boolean) => void };
        w.__navBegan?.("", true); // a page that loads (a reload) clears what the last one had under way, even if its terminal never starts
        let first = true, start = -1;
        const watch = () => {
          const root = document.documentElement;
          if (!root) return false;
          const began = () => { start = performance.now(); w.__navBegan?.(location.pathname, first); };
          if (root.hasAttribute("data-navigating")) began();
          new MutationObserver(() => {
            if (root.hasAttribute("data-navigating")) { if (start >= 0) first = false; began(); } // set again: a record is made even if the value did not change, so it is a new navigation
            else if (start >= 0) { const ms = performance.now() - start, was = first; start = -1; first = false; w.__navTook?.(location.pathname, ms, was); }
          }).observe(root, { attributes: true, attributeFilter: ["data-navigating"] });
          return true;
        };
        if (!watch()) { const o = new MutationObserver(() => { if (watch()) o.disconnect(); }); o.observe(document, { childList: true }); }
      });
    }
    hooks.tab?.(this, a);
    await cdp.send("WebAuthn.enable");
    a.auth = (await cdp.send("WebAuthn.addVirtualAuthenticator", { options: { protocol: "ctap2", transport: "internal", hasResidentKey: true, hasUserVerification: true, isUserVerified: true, automaticPresenceSimulation: true } })).authenticatorId;
    await slowDown(cdp, false, this.slowed);
  }
  // The session a page holds, and the account (or guest) it is.
  async session(a: Actor) {
    // omnishell 0.36 keeps the token in localStorage; the fork keeps it in sessionStorage.
    const token = await a.page.evaluate(() => { for (const s of [localStorage, sessionStorage]) { try { const t = JSON.parse(s.getItem("pronto-token") || "null")?.token; if (t) return t; } catch { /* next */ } } return null; });
    if (!token) throw new Error(`${a.key} has no session yet`);
    const claims = JSON.parse(atob(token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/")));
    return { token: token as string, id: claims.sub as string, guest: claims.guest === true || claims.acr === "0" };
  }
  // `seconds`: how long a `{actor.id}` or `{actor.token}` waits for the page's session, a guest's being minted as the page boots.
  async fill(text: string, seconds = 30): Promise<string> {
    let out = "";
    let last = 0;
    for (const m of text.matchAll(/\{([a-z][a-z0-9_]*)(?:\.(id|token|name))?\}/g)) {
      out += text.slice(last, m.index);
      last = m.index! + m[0].length;
      const [, name, part] = m;
      if (part) {
        const a = await this.actor(name);
        out += part === "name" ? a.name : (await whenSession(`${a.key}'s session`, seconds, () => this.session(a), sleep))[part as "id" | "token"];
      } else if (name === "uuid") out += crypto.randomUUID();
      else if (name === "past") out += new Date(Date.now() - 60000).toISOString().replace("Z", "000Z");
      else if (name === "run") out += this.id;
      else if (this.vars.has(name)) out += this.vars.get(name);
      else throw new Error(`nothing kept as {${name}}`);
    }
    return out + text.slice(last);
  }
  async fillAll(v: any): Promise<any> {
    if (typeof v === "string") return this.fill(v);
    if (Array.isArray(v)) return Promise.all(v.map((x) => this.fillAll(x)));
    if (v && typeof v === "object") return Object.fromEntries(await Promise.all(Object.entries(v).map(async ([k, x]) => [k, await this.fillAll(x)])));
    return v;
  }
  // The facts a flake report carries, asked now: the step that failed (none when every step passed), who runs beside, the host's load and swap, and the stack's restarts since the pass began.
  async facts(step?: Failure["step"]): Promise<Failure> {
    // What moves is taken first, so it describes the moment of failure; the reads that wait come after.
    const beside = this.beside(), load = readLoad();
    // Both reads are bounded (flakes.ts), side by side, so a stack or a host that does not answer holds the failure's report for 5 s at most.
    const [now, swap] = await Promise.all([readRestarts(), readSwap()]);
    const restarts = typeof now === "string" ? now : typeof restartsBefore === "string" ? restartsBefore : restartsSince(restartsBefore, now);
    return { step, beside, load, swap, restarts };
  }
  // Asked again until it holds, or the step's time runs out with what it last saw. A check that throws
  // `Settled` (a state the app says will not come right) ends it at once.
  async until(what: string, seconds: number, check: () => Promise<[boolean, unknown]>) {
    const end = Date.now() + seconds * 1000;
    let seen: unknown;
    for (;;) {
      let ok = false;
      try { [ok, seen] = await check(); } catch (e) { if ((e as Error).name === "Settled") throw e; seen = (e as Error).message; }
      if (ok) return;
      if (Date.now() > end) throw new Error(`${what}: still ${JSON.stringify(seen)} after ${seconds}s`);
      await sleep(0.25);
    }
  }
  // A page loaded: the app's own wait where it has one (app.ts `loaded`), else the document's load, the
  // screen the terminal draws once it has drawn one (`loaded.screen`), the loader's script gone once the
  // terminal has booted, and, where pages are served first (`loaded.adopted`), the shell's taking it over.
  // The limit a failure names is the wait it was in (flakes.ts loadWaits), not the step's: an `open` that fails in the screen wait has had 120 s, not 30.
  async loaded(p: Page) {
    if (hooks.loaded) { this.limit = ownLoadWait; return hooks.loaded(this, p); }
    const w = loadWaits(spec.loaded);
    this.limit = w.load;
    await p.waitForLoadState("load");
    if (w.screen) { this.limit = w.screen; await p.waitForSelector(spec.loaded.screen!, { state: "attached", timeout: w.screen * 1000 }); }
    if (await p.locator("script[data-pronto-boot]").count()) { this.limit = w.boot; await p.waitForSelector("script[data-pronto-boot]", { state: "detached", timeout: w.boot * 1000 }).catch(() => {}); }
    if (w.adopted) { this.limit = w.adopted; await this.adopted(p, w.adopted); }
  }
  // No served screen left: until the shell takes a served screen over (omnishell drops its data-served
  // then), it is markup with no handlers, and a click on it is lost (a published game's first click, on a
  // page four times slower). Asked before every gesture too, not only after a load: an app may reload the
  // page itself (a passkey sign-up, shell.js), and a service worker serves that reload at once, so a `see`
  // holds on its served markup while the click after it is lost (Studio's rc of 2026-11-07). A navigation
  // under way is asked again.
  async adopted(p: Page, t: number) {
    const end = Date.now() + t * 1000;
    for (;;) {
      const done = await p.evaluate(() => !document.querySelector(".shell-screen[data-served]")).catch(() => false);
      if (done) return;
      if (Date.now() > end) throw new Error(`the page was still served after ${t}s`);
      await sleep(0.1);
    }
  }
  async shot(a: Actor, label: string) { if (SHOTS) await a.page.screenshot({ path: `${SHOTS}/${this.s.id}-${label}-${a.key}.png` }); }

  // The CPU slowing is on for the page a step drives and off for the others, which sit idle.
  async heat(a: Actor | null) {
    for (const o of this.actors.values()) {
      const want = o === a;
      if (o.hot !== want) { o.hot = want; await slowCpu(o.cdp, want, this.slowed).catch(() => {}); }
    }
  }

  async step(st: Step): Promise<unknown> {
    // Its place, a kept value, then its flags (scenarios/gate.ts): a step for another place asks the door nothing.
    const g = await stepGate(st as Gated, { place: placeOf(new URL(URL_).hostname, onProduction),
      kept: (k) => this.vars.get(k), flip: TESTER ? Deno.env.get("FLAG") : undefined, blobsReadOnly: Deno.env.get("SCENARIO_BLOBS") === "read" }, flagOn);
    if (g.onHere) this.onHere.add(g.onHere);
    if (g.off) { this.skipped.add(g.off); if (flagsAbsent.has(g.off)) flagsHid = true; }
    if (g.also) this.skipped.add(g.also);
    if (!g.run) { this.skippedSteps.add(st); return; }
    if (g.flip && st.flag !== undefined) {
      // A flip tests its flag (FLAG, by `pronto-flags push`) as the tester, for whom alone the canary turns it on:
      // asked with the tester's session once the actor has it (the steps before its sign-in run as they are), and
      // off for the tester is a failure, never a skip.
      const who = st.by ? await this.actor(st.by) : null;
      const s = who ? await this.session(who).catch(() => null) : null;
      if (s && !s.guest && !(await ofrepAsk(st.flag, s.token))) throw new Error(`${st.flag} is off for the tester ${TESTER}, which this run tests`);
    }
    const t = st.timeout ?? 30, ms = t * 1000;
    this.limit = stepLimit(st);
    if ("http" in st) { await this.heat(null); return this.http(st, st.by ? await this.actor(st.by) : null, t); }
    // Several actors' steps at one instant: each is sent before any is answered.
    if ("together" in st) { await Promise.all(st.together.map((x: Step) => this.step(x))); return; }
    // Holds once one of its steps holds, all asked at once: which of two racing guests won.
    if ("any" in st) {
      try { await Promise.any(st.any.map((x: Step) => this.step(x))); } catch (e) {
        throw new Error(`none held: ${(e as AggregateError).errors.map((x) => (x as Error).message.split("\n")[0]).join(" | ")}`);
      }
      return;
    }
    const a = st.by ? await this.actor(st.by) : null;
    if (!a) throw new Error("a page step names its actor (by)");
    const p = a.page;
    const sel = async (s: string) => p.locator(await this.fill(s)).first();
    // What a person types into or taps: a screen is drawn (and its words shown) while the shell still holds it
    // `inert`, until it is ready (omnishell, shell.js releaseInitial), and a field inert takes no focus, so
    // Playwright's fill lands on nothing without failing. Wait, as a person does, for it to be live.
    const live = async (s: string) => { const l = await sel(s); await this.live(p, l, ms); return l; };
    await this.heat(a);
    // `fresh`: an expectation on what another actor changed, which a page reads on its next load: asked
    // for a few seconds, then the page is reloaded, until it holds or the step's time runs out.
    if (st.fresh) {
      const { fresh: _, ...once } = st;
      if (!expectations.some((k) => k in once)) throw new Error("fresh belongs to an expectation: " + JSON.stringify(once));
      const end = Date.now() + ms;
      for (;;) {
        try { return await this.step({ ...once, timeout: 3 }); } catch (e) {
          if (Date.now() > end) { this.limit = t; throw e; }
          await p.reload();
          await this.loaded(p);
        }
      }
    }
    // `repeat`: the action again until the expectation holds (asked first, for a moment, each time), at
    // most `max` times or until the step's time runs out. An action that finds nothing to act on is
    // not a failure while the expectation may still come: the last move's answer may be on its way.
    if ("repeat" in st) {
      const end = Date.now() + ms;
      for (let n = 0; ; n++) {
        try { return await this.step({ by: st.by, ...st.until, timeout: 0.25 }); } catch (e) {
          if ((e as Error).name === "Settled" || n >= st.max || Date.now() > end) { this.limit = t; throw new Error(`after ${n} of at most ${st.max}: ${(e as Error).message.split("\n")[0]}`); }
        }
        await this.step({ by: st.by, ...st.repeat, timeout: 5 }).catch(() => {});
      }
    }
    // A gesture on a page served first waits for the shell to take it over.
    if (spec.loaded.adopted && gestures.some((k) => k in st)) await this.adopted(p, t);
    // Actions.
    if ("open" in st) {
      // Errors queued in the page are reported before it is left; one that does not answer is no failure here, so `open` can replace a hung navigation.
      await this.flushes.get(p)?.flush(5000);
      await p.goto(openHref(await this.fill(st.open), URL_, onProduction || this.readOnly)); return this.loaded(p);
    }
    if ("reload" in st) { await this.flushes.get(p)?.flush(5000); await p.reload(); return this.loaded(p); }
    if ("revisit" in st) {
      // The tab closed, and the app opened again in a new one: the tab's sessionStorage goes with it.
      const to = await this.fill(st.revisit);
      await this.heat(null);
      await this.flushPage(p);
      if (this.stuck) throw new Error(this.stuck);
      await p.close();
      await this.tab(a);
      await a.page.goto(openHref(to, URL_, onProduction || this.readOnly));
      return this.loaded(a.page);
    }
    if ("rush" in st) {
      // Not waiting for the page: the press is the first thing the player does, on whatever is drawn first.
      const to = await this.fill(st.rush.open);
      // The page's entry script waits, when asked (holdPage), until the press is made: it mounts the terminal,
      // which takes the document's menu over, and a fast boot did that before a click's round trips were
      // over (PRONTO-114: the document's menu was gone before the game's own script was even asked for).
      let made!: () => void;
      const pressMade = new Promise<void>((ok) => { made = ok; });
      if (st.rush.holdPage) {
        await p.route(new RegExp(st.rush.holdPage), async (route) => {
          await Promise.race([pressMade, new Promise((ok) => setTimeout(ok, ms))]);
          await route.continue().catch(() => {});
        });
      }
      let held = "";
      try {
        await p.goto(openHref(to, URL_, onProduction || this.readOnly), { waitUntil: "commit" });
        if (st.rush.drawn) await (await sel(st.rush.drawn)).waitFor({ state: "attached", timeout: ms });
        await (await sel(st.rush.click)).click({ timeout: ms });
        held = await p.evaluate(() => (window as unknown as { __fp?: { pressed: string } }).__fp?.pressed ?? "");
      } finally { made(); }
      if (st.rush.heldBy && held !== st.rush.heldBy) {
        const page = await p.evaluate(() => ({ firstPaint: document.documentElement.getAttribute("data-first-paint"), fp: !!document.getElementById("fp"), fpHidden: document.getElementById("fp")?.hidden ?? null, boot: (document.getElementById("app") ?? document.body).dataset?.boot ?? null, at: Math.round(performance.now()) })).catch((e) => String(e));
        throw new Error(`the press was not held by the document's menu (held: "${held}", want "${st.rush.heldBy}"); the page then: ${JSON.stringify(page)}`);
      }
      return;
    }
    if ("click" in st) {
      if (typeof st.click === "string") return (await live(st.click)).click({ timeout: ms });
      const shown = async () => { for (const s of st.click) if (await (await sel(s)).isVisible()) return s; return null; };
      await this.until(`one of ${st.click.join(", ")} shown`, t, async () => [!!(await shown()), null]);
      return (await sel((await shown())!)).click({ timeout: ms });
    }
    // A mouse drag: pressed on the middle of `from`, moved in steps to the middle of `to`, let go.
    if ("drag" in st) {
      const box = async (s: string) => {
        const l = await sel(s);
        await l.waitFor({ state: "visible", timeout: ms });
        const b = await l.boundingBox();
        if (!b) throw new Error(`${s} has no box`);
        return { x: b.x + b.width / 2, y: b.y + b.height / 2 };
      };
      const from = await box(st.drag.from), to = await box(st.drag.to);
      await p.mouse.move(from.x, from.y);
      await p.mouse.down();
      await p.mouse.move(to.x, to.y, { steps: 12 });
      return p.mouse.up();
    }
    if ("leave" in st) return p.evaluate(() => { dispatchEvent(new Event("pagehide")); });
    if ("trigger" in st) return (await sel(st.trigger)).evaluate((e: HTMLElement) => e.click());
    if ("check" in st) return (await sel(st.check)).check({ timeout: ms });
    if ("press" in st) return p.keyboard.press(st.press);
    if ("fill" in st) return (await live(st.fill.in)).fill(await this.fill(st.fill.value), { timeout: ms });
    if ("select" in st) return (await live(st.select.in)).selectOption(await this.fill(st.select.value), { timeout: ms });
    if ("upload" in st) return (await sel(st.upload.in)).setInputFiles(here("./fixtures/" + st.upload.file).pathname);
    if ("submit" in st) return (await sel(st.submit)).evaluate((f: HTMLFormElement) => f.requestSubmit());
    // An error thrown before the error reporter has asked for its flag is never reported: the throw
    // waits for the reporter to say it has settled (the hatch marks <html data-errors>). A step with `detail` also
    // waits for the journeys reporter's detail flag to have answered (<html data-error-detail>): an error thrown
    // before it is a name alone. The plain check never waits on it.
    if ("throw" in st) { const message = await this.fill(st.throw); await p.waitForSelector((st as { detail?: boolean }).detail ? "html[data-errors][data-error-detail]" : "html[data-errors]", { state: "attached", timeout: 60_000 }); if ((st as { detail?: boolean }).detail && await p.evaluate(() => document.documentElement.dataset.errorDetail) === "failed") throw new Error("the detail flag could not be read (<html data-error-detail=failed>): the check cannot see the detail"); return p.evaluate((m) => { setTimeout(() => { throw new Error(m); }, 0); }, message); }
    if ("closeDialogs" in st) return p.evaluate(() => document.querySelectorAll("dialog[open]").forEach((d) => (d as HTMLDialogElement).close()));
    if ("pay" in st) {
      // The app's checkout (tests/checkout.ts: the stand-in's pay button, or Stripe's sandbox card form).
      const { checkoutOpens, pay } = await import(here("./checkout.ts").href);
      await checkoutOpens(p, ms);
      await pay(p);
      // Back at the app from the checkout, loaded as an `open` is. The stand-in's checkout is on the app's
      // origin too, so its path is no return.
      await p.waitForURL((u) => u.origin === new URL(URL_).origin && !/\/fake\/stripe\/pay\//.test(u.pathname), { timeout: ms });
      await this.loaded(p);
      return hooks.paid?.(this, a);
    }
    if ("database" in st) {
      // SQL run as the stack's owner, at hand only: what `pronto-armies push --local` does to a stack, done by a scenario
      // while its page is open (a row the page learns of through its shape). The slot's DATABASE_PG_PORT and the
      // owner's login are the stack's own (.bayt/process-compose.yaml); the database is POSTGRES_DB, else the app's (`database`).
      const refused = databaseRefusal(URL_, onProduction);
      if (refused) throw new Error(refused);
      selection.observe(this.s.id, "SQL", "direct");
      const port = Deno.env.get("DATABASE_PG_PORT");
      if (!port) throw new Error("a database step needs DATABASE_PG_PORT, which a slot's commands have");
      const db = Deno.env.get("POSTGRES_DB") ?? spec.database;
      if (!db) throw new Error("a database step needs the app's `database` (tests/scenarios/*.cue) or POSTGRES_DB");
      // The stack's own postgres binaries (.mise.host.toml) when none is named: a shim on PATH may have no version set here. The postgres tool is declared in the host profile only (apps/brawl-chess/.mise.host.toml), so mise must run with MISE_ENV=host.
      let psql = Deno.env.get("PSQL") ?? "psql";
      if (!Deno.env.get("PSQL")) {
        let found = "";
        // The tool is installed under its alias in the host profile (Linux), or under its github name (macOS): try both.
        for (const name of ["postgres-3e889cd904bd", "github:theseus-rs/postgresql-binaries"]) {
          const w = await new Deno.Command("mise", { args: ["where", name], env: { ...Deno.env.toObject(), MISE_ENV: "host" }, stdout: "piped", stderr: "null" }).output().catch(() => null);
          found = w?.success ? new TextDecoder().decode(w.stdout).trim() : "";
          if (found) break;
        }
        if (found) psql = found + "/bin/psql";
      }
      const r = await new Deno.Command(psql, {
        args: ["-X", "-q", "-At", "-v", "ON_ERROR_STOP=1", "-c", await this.fill(st.database)],
        clearEnv: true, env: psqlEnv(Deno.env.toObject(), port, db, Deno.env.get("POSTGRES_PASSWORD") ?? "postgres"),
        stdout: "piped", stderr: "piped",
      }).output();
      if (!r.success) throw new Error(`database step failed: ${new TextDecoder().decode(r.stderr).trim()}`);
      return;
    }
    if ("pause" in st) return sleep(st.pause);
    if ("shot" in st) return this.shot(a, st.shot);
    if ("keep" in st) {
      for (const [name, k] of Object.entries(st.keep as Record<string, any>)) {
        const l = await sel(k.of);
        await l.waitFor({ state: "attached", timeout: ms });
        const v = k.value ? await l.inputValue() : k.text ? await l.textContent() : await l.getAttribute(k.attr);
        if (v == null) throw new Error(`nothing to keep as ${name} from ${k.of}`);
        this.vars.set(name, v);
      }
      return;
    }
    // Expectations.
    if ("see" in st) return (await sel(st.see)).waitFor({ state: "visible", timeout: ms });
    if ("hidden" in st) return (await sel(st.hidden)).waitFor({ state: "hidden", timeout: ms });
    if ("attached" in st) return (await sel(st.attached)).waitFor({ state: "attached", timeout: ms });
    if ("asked" in st) return this.until(`an address holding ${st.asked}`, t, () => Promise.resolve([a.asked.some((u) => u.includes(st.asked)), a.asked.length]));
    // What a `block` refused, by the address or the body the page sent: the page may be gone (a refused navigation leaves the browser's error page), so no read of it is asked.
    // The pattern may name a kept value (a guest's token) that a body can match: it is tested filled in, and said as written.
    if ("blocked" in st) {
      const matches = await this.fill(st.blocked.matches);
      return this.until(`a refused request at ${st.blocked.path} matching ${st.blocked.matches}`, t, () => Promise.resolve(blockedHolds(a.blocked, st.blocked.path, matches)));
    }
    if ("never" in st) { const hit = a.asked.find((u) => u.includes(st.never)); if (hit) throw new Error(`the page asked for ${hit}`); return; }
    if ("count" in st) {
      const l = p.locator(await this.fill(st.count.of));
      return this.until(`count of ${st.count.of}`, t, async () => { const n = await l.count(); return [st.count.is !== undefined ? n === st.count.is : n >= st.count.atLeast, n]; });
    }
    if ("text" in st) {
      const want = st.text.msg ? messages[st.text.msg] : st.text.is !== undefined ? await this.fill(st.text.is) : null;
      if (st.text.msg && want === undefined) throw new Error(`no message ${st.text.msg} in ${spec.messages}`);
      const has = st.text.has !== undefined ? await this.fill(st.text.has) : null;
      const l = await sel(st.text.of);
      return this.until(`text of ${st.text.of}`, t, async () => { const v = await l.textContent({ timeout: 1000 }); return [(want === null || v === want) && (has === null || !!v?.includes(has)), v]; });
    }
    if ("value" in st) {
      const want = await this.fill(st.value.is), l = await sel(st.value.of);
      return this.until(`value of ${st.value.of}`, t, async () => { const v = await l.inputValue({ timeout: 1000 }); return [v === want, v]; });
    }
    if ("attr" in st) {
      const { name, is, matches, below, failing, says } = st.attr, l = await sel(st.attr.of);
      const want = is !== undefined ? await this.fill(is) : null, re = matches !== undefined ? new RegExp(await this.fill(matches)) : null;
      return this.until(`${name} of ${st.attr.of}`, t, async () => {
        const v = await l.getAttribute(name, { timeout: 1000 });
        // The app reports a state that will not come right (a preview that is broken): the step fails at
        // once with what the app says of it, not after its time is spent.
        if (failing !== undefined && v === failing) throw Object.assign(new Error(`${name} of ${st.attr.of} is ${v}: ${says ? await l.getAttribute(says, { timeout: 1000 }) : ""}`), { name: "Settled" });
        return [v !== null && (want === null || v === want) && (!re || re.test(v)) && (below === undefined || Number(v) < below), v];
      });
    }
    if ("attrs" in st) {
      const l = p.locator(await this.fill(st.attrs.of)), are = await this.fillAll(st.attrs.are);
      return this.until(`${st.attrs.name} of each ${st.attrs.of}`, t, async () => { const v = await l.evaluateAll((es, n) => es.map((e) => e.getAttribute(n)), st.attrs.name); return [same(v, are), v]; });
    }
    if ("address" in st) {
      const re = new RegExp(await this.fill(st.address.matches));
      return this.until("the address", t, async () => [re.test(p.url()), p.url()]);
    }
    if ("image" in st) {
      const l = await sel(st.image.of);
      return this.until(`the image ${st.image.of}`, t, async () => {
        const v = await l.evaluate((i: HTMLImageElement) => i.complete && i.naturalWidth > 0 && i.checkVisibility() ? [i.naturalWidth, i.naturalHeight] : null);
        return [same(v, [st.image.width, st.image.height]), v];
      });
    }
    // The screen inside the phone's side gutter at every width named, and every control a fingertip
    // tall (giselle's measure, apps/giselle/tests/acceptance.ts): every box, text included, once the
    // page is at rest.
    if ("layout" in st) {
      const { of, gutter, tall, widths } = st.layout, size = p.viewportSize()!;
      for (const width of widths ?? [size.width]) {
        await p.setViewportSize({ width, height: size.height });
        // Playwright stops polling on a truthy Promise, even one that resolves to false.
        await p.waitForFunction(() => document.getAnimations().every((x) => x.playState !== "running" || x.effect?.getComputedTiming().endTime === Infinity)
          && document.fonts.status === "loaded", undefined, { timeout: ms });
        const wrong = await (await sel(of)).evaluate((root, [g, h]) => {
          const w = document.documentElement.clientWidth, out: string[] = [];
          if (document.documentElement.scrollWidth > w) out.push(`the page scrolls sideways, ${document.documentElement.scrollWidth} wide in ${w}`);
          for (const el of root.querySelectorAll("*")) {
            const r = el.getBoundingClientRect();
            if (r.width === 0 || r.height === 0) continue;
            const name = () => `${el.localName}.${el.className} "${((el.textContent ?? "").trim() || el.getAttribute("name") || "").slice(0, 30)}"`;
            if (r.left < g || r.right > w - g) out.push(`${name()} at ${Math.round(r.left)}-${Math.round(r.right)} of ${w}`);
            if (el.matches("input:not([type=hidden]), select, textarea, button, a") && r.height < h) out.push(`${name()} is ${Math.round(r.height)}px tall`);
          }
          return out;
        }, [gutter, tall] as [number, number]);
        if (wrong.length) { await p.setViewportSize(size); throw new Error(`${of} at ${width}px: ${wrong.join("; ")}`); }
      }
      return p.setViewportSize(size);
    }
    // Whole inside the box of its nearest `within` ancestor, under no element named in `clear`, and the
    // element found at its middle: read in full, neither cut off by its panel nor covered (PRONTO-143).
    if ("inView" in st) {
      const { of, within, clear } = st.inView, l = await sel(of);
      await l.waitFor({ state: "visible", timeout: ms });
      return this.until(`${of} in full view`, t, async () => {
        const why = await l.evaluate((h: Element, [w, c]) => {
          const face = h.closest(w as string);
          if (!face) return `not inside ${w}`;
          const r = h.getBoundingClientRect(), f = face.getBoundingClientRect();
          if (r.top < f.top - 1 || r.bottom > f.bottom + 1 || r.left < f.left - 1 || r.right > f.right + 1) return `cut off by ${w} (${Math.round(r.top)}..${Math.round(r.bottom)} in ${Math.round(f.top)}..${Math.round(f.bottom)})`;
          for (const s of c as string[]) {
            const o = document.querySelector(s)?.getBoundingClientRect();
            if (o && o.left < r.right && o.right > r.left && o.top < r.bottom && o.bottom > r.top) return `under ${s}`;
          }
          const at = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
          return at === h || h.contains(at) ? "" : `covered by ${at?.className || at?.localName}`;
        }, [within, clear ?? []] as [string, string[]]);
        return [why === "", why];
      });
    }
    if ("response" in st) {
      const r = st.response, to = await this.fill(r.to);
      // Started before the step that causes the response: if that step fails, or a wedged page is
      // run again, nobody awaits this and its timeout must not crash the runner (scenarios/early.ts).
      // A step that is a gesture on the page (a click, a submit, a trigger) takes the answer by a route too,
      // which fetches it itself and hands the page a copy: the page's own success path may navigate right
      // after it reads the answer (location.assign), and Chrome then drops the body ("No resource with given
      // identifier") before a listener on the page's response could read it (PRONTO-422). The first of the
      // two to have it wins. A route holds the request until the runner answers it, and a beacon the page
      // sends as it leaves, throws or reloads (the tracker's, the first load's) does not survive being held:
      // those steps keep to the listener, whose predicate reads the body as the response arrives, and an answer
      // whose body is dropped is no answer, the old page's still in flight when a reload began (a slow
      // preview shows it, as a tracker's first pageview): the wait goes on for the new page's.
      let seen = { status: 0, body: "", sent: "" };
      let taken = false, dropped = "", skipped = "";
      // The pattern the request's body must match (r.sent), compiled once; the last body that did not is kept for the timeout's message.
      const sentRe = r.sent ? new RegExp(r.sent, "s") : null;
      let answered!: () => void, failed!: (e: Error) => void;
      const got = early(new Promise<void>((resolve, reject) => {
        const timer = setTimeout(() => reject(new Error(`no ${r.method} ${to} was answered within ${ms} ms${dropped ? ` (every answer's body was dropped: ${dropped})` : ""}${skipped ? ` (the last request skipped was sent ${skipped.slice(0, 300)}, which does not match ${r.sent})` : ""}`)), ms);
        answered = () => { clearTimeout(timer); resolve(); };
        failed = (e) => { clearTimeout(timer); reject(e); };
      }));
      const match = (u: URL) => u.href.includes(to);
      // A request whose body is not the one the step names (r.sent) is no answer to it: the first POST
      // to the address (another beacon, an earlier batch) is skipped, and the wait goes on.
      const wanted = (sent: string) => {
        if (!sentRe || sentRe.test(sent)) return true;
        skipped = sent;
        return false;
      };
      const routed = ["click", "submit", "trigger"].some((k) => k in (r.when ?? {}));
      if (routed) await p.route(match, async (route) => {
        if (route.request().method() !== r.method) return route.fallback();
        try {
          const res = await route.fetch();
          const answer = { status: res.status(), body: res.status() === 204 ? "" : await res.text(), sent: route.request().postData() ?? "" };
          await route.fulfill({ response: res, body: res.status() === 204 ? undefined : answer.body });
          if (!taken && wanted(answer.sent)) { taken = true; seen = answer; answered(); }
        } catch (e) {
          await route.abort().catch(() => {});
          failed(new Error(`${r.method} ${to} could not be taken or handed to the page: ${(e as Error).message}`));
        }
      });
      p.waitForResponse(async (x) => {
        if (taken) return true;
        if (!x.url().includes(to) || x.request().method() !== r.method) return false;
        try {
          const sent = x.request().postData() ?? "";
          if (!wanted(sent)) return false;
          const answer = { status: x.status(), body: x.status() === 204 ? "" : await x.text(), sent };
          if (!taken) { taken = true; seen = answer; answered(); }
        } catch (e) { dropped = (e as Error).message; return false; }
        return true;
      }, { timeout: ms }).catch(() => {});
      try {
        await this.step({ by: st.by, timeout: st.timeout, ...r.when });
        await got;
      } finally { if (routed) await p.unroute(match).catch(() => {}); }
      const { status, body } = seen;
      if (status !== r.status) throw new Error(`${r.method} ${to} answered ${status}, not ${r.status}: ${body.slice(0, 200)}`);
      if (r.matches && !new RegExp(r.matches).test(body)) throw new Error(`${r.method} ${to} answered ${body.slice(0, 200)}, which does not match ${r.matches}`);
      if (sentRe && !sentRe.test(seen.sent)) throw new Error(`${r.method} ${to} was sent ${seen.sent.slice(0, 300)}, which does not match ${r.sent}`);
      return;
    }
    // The network.
    if ("hold" in st) {
      const { to, method, seconds } = st.hold;
      // With no seconds the request waits for the `release` step, not for a clock the steps before it can outrun
      // (a slow sign-up used up a 12 s hold before the check of the late answer ran).
      let gate: Promise<void> | undefined;
      if (seconds === undefined) { gate = new Promise<void>((open) => a.releases.set(to, open)); }
      await a.ctx.route(new RegExp(to), async (route) => {
        if (route.request().method() === method) await (gate ?? new Promise((r) => setTimeout(r, seconds * 1000)));
        await route.continue().catch(() => {});
      });
      return;
    }
    if ("release" in st) {
      const open = a.releases.get(st.release);
      if (!open) throw new Error(`nothing is held at ${st.release}`);
      open();
      return;
    }
    if ("block" in st) {
      // A request the page makes is refused, as a network that is down refuses it: for a step that would leave the page (a provider's
      // sign-in, whose real broker or Google a test must never reach) and is asked what it sent before it goes.
      await a.ctx.route(new RegExp(st.block), refuse(() => a.blocked));
      return;
    }
    // Sign-in.
    if ("signUp" in st) {
      // The terminal's passkey register, which the app shows nobody (decision-signup): a test's own
      // way to a new account, as Google's would need a person at Google.
      // Before omnishell 0.37 the strip holds a hidden register button, pressed as it is; from 0.37 the chip opens a panel, its passkey way opens a name
      // field (it may stay empty), and the go button after it makes the account and answers the device's dialog, the virtual authenticator here. Whichever
      // the strip draws first says which. Each press waits for its own element, in the step's time (a minute where it names none), and a failure names it.
      // One deadline for the whole sign-up, each wait taking what is left of it.
      const end = Date.now() + stepLimit(st) * 1000, left = () => Math.max(1000, end - Date.now());
      await p.locator("body > nav .shell-register, body > nav .shell-signin").first().waitFor({ state: "attached", timeout: left() });
      // The presses are repeated when a step is lost between them (stack.ts signUp: omnishell 0.40's commitGuest replaces the open panel).
      const at = (sel: string) => p.locator(sel).first();
      // A call's own time, never past the sign-up's deadline.
      const within = (cap: number) => Math.max(500, Math.min(cap, end - Date.now()));
      let filled = "";
      await signUp({
        has: async (sel) => (await p.locator(sel).count()) > 0,
        // The go button is pressed only with the name in the field (a fill that did not hold would name the account for the device).
        press: (sel) => at(sel).evaluate((e: HTMLElement, want: string | null) => {
          if (want !== null && (e.closest("form")?.querySelector("input") as HTMLInputElement | null)?.value !== want) return false;
          e.click();
          return true;
        }, sel.includes("shell-passkey-go") ? filled : null, { timeout: within(5000) }).then((ran) => ran, () => false),
        // Set as the press is made, in the page: the strip is `display: none` on a play screen (Bonk Chess), where Playwright's fill waits for a visible field and never gets one,
        // while the press (a click run in the page) does not look. The input event is what the form reads.
        fill: (sel, value) => at(sel).evaluate((e: HTMLInputElement, v: string) => {
          e.value = v;
          e.dispatchEvent(new Event("input", { bubbles: true }));
          e.dispatchEvent(new Event("change", { bubbles: true }));
          return e.value === v;
        }, value, { timeout: within(5000) }).then((held) => { if (held) filled = value; return held; }, () => false),
        expanded: async () => (await p.locator("body > nav .shell-signin").first().getAttribute("aria-expanded", { timeout: within(2000) }).catch(() => null)) === "true",
        finished: async () => {
          let timer: ReturnType<typeof setTimeout> | undefined;
          const strip = await Promise.race([
            p.evaluate(() => ({ auth: document.body.dataset.auth ?? null, hasPerson: !!document.querySelector("body > nav .shell-person") })).catch(() => null),
            new Promise<null>((r) => { timer = setTimeout(() => r(null), within(2000)); }),
          ]);
          clearTimeout(timer);
          return strip !== null && personStrip(strip);
        },
        sleep: async (n) => { await sleep(n / 1000); },
        now: () => Date.now(),
      }, (await p.locator("body > nav .shell-register").count()) > 0, end, 3000, 250, st.by);
      try {
        await this.until("an account's session", left() / 1000, async () => { const s = await this.session(a); return [!s.guest, s.guest]; });
      } catch (e) {
        // What the strip was left showing, so a failed sign-up is read from the log and not guessed at: the token's presence and length, never its value.
        const dom = await p.evaluate(() => { const t = localStorage.getItem("pronto-token"); return { auth: document.body.dataset.auth ?? null, nav: document.querySelector("body > nav")?.outerHTML.slice(0, 6000) ?? null, token: t === null ? "none" : `${t.length} chars` }; }).catch((x) => ({ auth: null, nav: null, token: `unread (${(x as Error).message.split("\n")[0]})` }));
        throw new Error(`${(e as Error).message}; body[data-auth]=${dom.auth}; token ${dom.token}; nav ${dom.nav}`);
      }
      return hooks.signedUp ? hooks.signedUp(this, a) : this.loaded(p);
    }
    if ("signIn" in st) {
      // The tester's passkey, which exists already: imported into this actor's virtual authenticator, and
      // pressed on the app's sign-in (`signIn`: what opens it, the first of them shown, and its passkey
      // button), as a player with a passkey signs in. Without a credential (at hand, where there is no
      // tester) the actor first makes an account the way signUp does and signs out, so the same clicks are
      // run against the passkey it holds.
      // The counter starts at the clock, not at the secret's: the secret is one passkey every run imports, and a
      // server that wants each assertion's counter above the last it saw refuses a run that starts where the
      // one before did (a 401 at /auth/login/verify, 2026-11-07).
      // Scenarios side by side sign in with that one passkey, each from its own authenticator: two that start
      // in the same second assert the same counter, and the server refuses the second (a 401 at
      // /auth/login/verify, PRONTO-122). So the tester signs in one scenario at a time, each importing a
      // counter above the last one this run gave, and holds the turn until its session is the account's.
      const how = spec.signIn;
      if (!how) throw new Error("a signIn step needs the app's `signIn` (tests/scenarios/*.cue)");
      const signIn = async () => {
        await this.step({ by: st.by, click: how.open });
        await this.step({ by: st.by, click: how.passkey });
        this.limit = 60;
        await this.until("the tester's session", 60, async () => { const s = await this.session(a).catch(() => null); return [!!s && !s.guest && (!TESTER || s.id === TESTER), s]; });
      };
      const cred = Deno.env.get("FLAGS_TESTER_CREDENTIAL");
      if (cred) {
        const c = JSON.parse(cred);
        const release = await testerTurn();
        try {
          testerCount = Math.max(c.signCount ?? 0, testerClock(), testerCount + 2);
          await a.cdp.send("WebAuthn.addCredential", { authenticatorId: a.auth, credential: { credentialId: c.credentialId, isResidentCredential: true, rpId: c.rpId, privateKey: c.privateKey, userHandle: c.userHandle, signCount: testerCount } });
          await signIn();
        } finally { release(); }
        return this.loaded(p);
      }
      if (onProduction) throw new Error("signIn on production needs FLAGS_TESTER_CREDENTIAL");
      await this.step({ by: st.by, signUp: true });
      await this.step({ by: st.by, trigger: "body > nav .shell-signout" });
      await sleep(3);
      await this.step({ by: st.by, see: how.open[0], timeout: 120 });
      await signIn();
      return this.loaded(p);
    }
    // Google through the local broker's stand-in (pronto-identity's hydra/fake.ts): the strip's button, the
    // broker's page, the stand-in's "Continue as <person>", and back with a session. A scenario that has one
    // needs the stand-in, and is skipped against a deployed app (below).
    if ("google" in st) {
      // The strip is hidden on some screens and its panel closed elsewhere: the provider's link is pressed in the page, as the page's own Google button does.
      const who = await this.fill(st.google);
      const link = p.locator('.login-provider[data-provider="google"][href], .shell-provider[data-provider="google"][href]').first();
      await link.waitFor({ state: "attached", timeout: ms });
      await link.evaluate((e: HTMLElement) => e.click());
      const person = p.locator(`a.go[href*="/fake/google/approve"][href$="who=${who}"]`);
      const broker = p.locator('a.go[href*="/login/continue"]');
      this.limit = 60;
      return this.until(`a session as Google's ${who}`, 60, async () => {
        if (await person.isVisible()) await person.click();
        else if (await broker.isVisible()) await broker.click();
        const s = await this.session(a).catch(() => null);
        return [!!s && !s.guest, p.url()];
      });
    }
    if ("doorProbe" in st) {
      // signin_door's live check (PRONTO-268): the identity broker's door probe, as this actor's session. The broker
      // is where Google sign-in's start sends a browser (the auth service's 303, not followed); its probe asks the
      // app's signin_door with this session and, where it is on, exchanges a code no one was given through the
      // airlock's door: `credential` is Google's invalid_grant, the airlock having added the client's credential.
      // Read-only: no one signs in. At hand the broker (the stand-in front) has no door and answers 404.
      const { token } = await this.session(a);
      const start = await a.ctx.request.fetch(new URL("/auth/oidc/google/start?return=/", URL_).href, { maxRedirects: 0, failOnStatusCode: false });
      const to = start.headers()["location"];
      if (!to) throw new Error(`Google sign-in's start answered ${start.status()} with no broker to go to`);
      const broker = new URL(to, URL_).origin;
      const want = onProduction ? 200 : 404;
      const res = await anon.fetch(`${broker}/probe/door`, { method: "POST", headers: { "content-type": "application/json", authorization: `Bearer ${token}` }, data: JSON.stringify({ tenant: new URL(URL_).origin }), failOnStatusCode: false });
      const answer = await res.json().catch(() => null);
      if (res.status() !== want || (onProduction && answer?.door !== "credential")) throw new Error(`${broker}/probe/door answered ${res.status()} ${JSON.stringify(answer)}, not ${want}${onProduction ? " {door: credential}" : ""}`);
      return;
    }
    // The app's own (schema.cue's `#Gestures`, tests/scenarios/app.ts).
    for (const [kind, run] of Object.entries(hooks.steps ?? {})) if (kind in st) return run(this, st, a);
    throw new Error("a step of no known kind: " + JSON.stringify(st));
  }

  // Waits until the field has no `inert` ancestor, in its own frame and up through the frames that hold it
  // (a preview is a frame of the page): an observable state, with no retry and no longer timeout. The
  // selector is asked again each time, as a click asks it: a page may keep a leaving copy of what it
  // redraws (a card drawn from the stock, inert while it goes), and the live one is the one meant.
  async live(_p: Page, loc: Locator, ms: number): Promise<Locator> {
    const end = Date.now() + ms;
    for (let held = "";;) {
      held = await loc.first().evaluate((el) => {
        for (let e: Element | null = el as Element, w: Window = window; e;) {
          const i = e.closest("[inert]");
          if (i) return `${i.localName}${i.id ? "#" + i.id : ""}.${i.className} ${i.outerHTML.slice(0, 160)}`;
          try { e = w.frameElement; w = w.parent; } catch { return ""; }
        }
        return "";
      }, undefined, { timeout: Math.max(1, end - Date.now()) }).catch((e) => `not there: ${(e as Error).message.split("\n")[0]}`);
      if (held === "") return loc;
      if (Date.now() > end) throw new Error(`never live after ${ms / 1000}s, held by ${held}`);
      await sleep(0.1);
    }
  }
  async http(st: Step, a: Actor | null, t: number) {
    const h = st.http, path = await this.fill(h.path);
    selection.observe(this.s.id, h.method ?? "GET", String(h.path).split("?")[0]);
    // A path on another origin than the app's door (a published game's address, read from a listing a maker wrote) is
    // a page another party controls (PRONTO-837). It is asked as no one, in a request context of its own (no session, no
    // cookie, no header, no body), follows no redirect (a 3xx is its answer, so it cannot send the runner to an address
    // only the runner's network reaches, nor pass on the door's answer), keeps nothing, and a failure quotes its status
    // alone. A path on the door follows redirects only onto the door's own host or a name under it, on any port (its
    // sign-in start sends a browser to the broker: id.<host> where it is released, another port at hand); a redirect
    // anywhere else is its answer. A write (not GET or HEAD) is asked again only after a 301, 302 or 303, as GET; any other 3xx (307 and 308 above all) is never
    // followed: the answer is the step's, with or without a body, on the door's origin or off it, since a server's redirect must not send a write twice.
    // A hop that leaves the door's origin is asked in a context of its own, with no session, cookie or body; it carries the
    // step's User-Agent and Accept headers, nothing else (the broker reads the User-Agent, PRONTO-738: signin_webview_live),
    // since only the app's own names are followed. An answer that ends on another origin is neither kept nor quoted.
    const door = new URL(URL_), url = new URL(path, URL_), foreign = url.origin !== door.origin;
    const ours = (u: URL) => u.hostname === door.hostname || u.hostname.endsWith(`.${door.hostname}`);
    if (foreign && (h.keep || h.keepText || h.body !== undefined)) throw new Error(`${h.method} ${path}: a step to another origin sends no body and keeps nothing`);
    const headers: Record<string, string> = foreign ? {} : await this.fillAll(h.headers ?? {});
    // What a hop onto the app's own other origin carries: of the step's headers, only those that say what asks
    // (never a credential, nor a secret a scenario put in a header of its own), and only as the scenario wrote them:
    // a value filled from a kept one ({token}, a session) never crosses.
    const owned = Object.fromEntries(Object.entries((h.headers ?? {}) as Record<string, unknown>)
      .filter(([k, v]) => /^(user-agent|accept|accept-language)$/i.test(k) && typeof v === "string" && !/\{[^}]*\}/.test(v)) as [string, string][]);
    if (!h.anon && !foreign) {
      if (!a) throw new Error("an http step with a session names its actor (by)");
      // A guest's session is minted as the page boots: waited for, as the page itself waits for it.
      let token = "";
      await this.until(`${a.key}'s session`, t, async () => { token = (await this.session(a)).token; return [true, null]; });
      headers.Authorization = `Bearer ${token}`;
    }
    const body = h.body === undefined ? undefined : await this.fillAll(h.body);
    if (body !== undefined && typeof body !== "string") headers["Content-Type"] ??= "application/json";
    const ctx = h.anon || !a ? anon : a.ctx.request;
    const send = async (): Promise<{ status: number; headers: Record<string, string>; text: string; away: boolean }> => {
      const via = foreign ? await request.newContext({ ignoreHTTPSErrors: true }) : ctx;
      // The context a hop off the door's origin is asked in, made at its first such hop.
      let apart: Awaited<ReturnType<typeof request.newContext>> | undefined;
      let end = url;
      try {
        const res = foreign
          ? await via.fetch(url.href, { method: h.method, failOnStatusCode: false, maxRedirects: 0 })
          : await (async () => {
            let at = url, method = h.method ?? "GET", data = typeof body === "string" ? body : body === undefined ? undefined : JSON.stringify(body);
            for (let hop = 0;; hop++) {
              end = at;
              const home = at.origin === door.origin;
              const res = home
                ? await via.fetch(at.href, { method, headers, data, failOnStatusCode: false, maxRedirects: 0 })
                : await (apart ??= await request.newContext({ ignoreHTTPSErrors: true })).fetch(at.href, { method, headers: owned, failOnStatusCode: false, maxRedirects: 0 });
              const to = res.status() >= 300 && res.status() < 400 ? res.headers()["location"] : undefined;
              const again = follow(res.status(), method, to, at);
              if (again.answer || hop >= 20 || !ours(again.next)) return res;
              if (again.get) { method = "GET"; data = undefined; }
              at = again.next;
            }
          })();
        return { status: res.status(), headers: res.headers(), text: await res.text(), away: foreign || end.origin !== door.origin };
      } finally { if (foreign) await via.dispose(); await apart?.dispose(); }
    };
    const ask = async (): Promise<[boolean, unknown]> => {
      const res = await send(), text = res.text;
      if (res.away && (h.keep || h.keepText)) return [false, `${res.status} (ended on another origin, whose answer is not kept)`];
      let json: any = null, isJson = false;
      try { json = JSON.parse(text); isJson = true; } catch { /* not JSON */ }
      const e = h.expect, s = res.status;
      const texts = Object.entries((h.keepText ?? {}) as Record<string, string>).map(([name, re]) => [name, text.match(new RegExp(re))?.[1]] as const);
      const misses = e.jsonTypes === undefined ? [] : typeMisses(isJson ? json : undefined, e.jsonTypes);
      const ok = (e.status === undefined || s === e.status) && (!e.refused || s >= 400)
        && (e.length === undefined || (Array.isArray(json) && json.length === e.length))
        && (e.json === undefined || holds(json, await this.fillAll(e.json)))
        && misses.length === 0
        && (e.has === undefined || (await this.fillAll(e.has) as string[]).every((x) => text.includes(x)))
        && (e.lacks === undefined || (await this.fillAll(e.lacks) as string[]).every((x) => !text.includes(x)))
        && (e.header === undefined || Object.entries(await this.fillAll(e.header) as Record<string, string>).every(([k, v]) => res.headers[k] === v))
        && texts.every(([, got]) => got !== undefined);
      // A `keep` path with no value is kept as "undefined" on purpose, not failed: `ifKept` skips the steps that
      // use it (an empty production listing before a Publish lists the game, PRONTO-613).
      if (ok) for (const [name, at] of Object.entries((h.keep ?? {}) as Record<string, string>)) this.vars.set(name, String(at.split(".").reduce((o: any, k) => o?.[k], json)));
      if (ok) for (const [name, got] of texts) this.vars.set(name, got as string);
      // What a `has` wanted and the answer lacks, and what a `lacks` refused and it holds, said before the text (a failure's first line is what most reports quote): a failure names its own cause (a known gap's `matches` reads it).
      const wanted = e.has === undefined ? [] : (await this.fillAll(e.has) as string[]).filter((x) => !text.includes(x));
      const unwanted = e.lacks === undefined ? [] : (await this.fillAll(e.lacks) as string[]).filter((x) => text.includes(x));
      const cause = `${wanted.length ? ` [missing: ${wanted.join(", ")}]` : ""}${unwanted.length ? ` [present, refused: ${unwanted.join(", ")}]` : ""}${misses.length ? ` [expected a top-level ${misses.join("; ")}]` : ""}`;
      return [ok, res.away ? `${s} (another origin's answer, not quoted${e.jsonTypes ? `; wanted jsonTypes ${Object.entries(e.jsonTypes).map(([k, t]) => `${k}: ${t}`).join(", ")}` : ""})` : `${s}${cause} ${text.slice(0, e.has || e.lacks ? 1500 : 300)}`];
    };
    if (st.poll) return this.until(`${h.method} ${path}`, t, ask);
    const [ok, seen] = await ask();
    if (!ok) throw new Error(`${h.method} ${path} answered ${seen}`);
  }

  async run(): Promise<string | null> {
    const t0 = Date.now();
    // Each step's start and length, so a failure says where the time went.
    const took: string[] = [];
    for (const [i, st] of this.s.steps.entries()) {
      const at = Date.now();
      try {
        await Promise.race([this.step(st), this.stalled]);
        if (this.refused.length) throw new Error(this.wrote());
        took.push(`  step ${i + 1} at ${((at - t0) / 1000).toFixed(1)}s (${new Date(at).toISOString().slice(11, 23)}) took ${((Date.now() - at) / 1000).toFixed(1)}s: ${JSON.stringify(st).slice(0, 120)}`);
      } catch (e) {
        const failedAt = Date.now(); // the navigations under way are measured to here, not to when the report has asked every page
        clearInterval(this.beat);
        const { why, ...what } = st;
        // Taken first: the report below asks every page and takes seconds, and the host and its neighbours move meanwhile.
        const wait = (e as Error).message.split("\n").filter((l) => /waiting for/.test(l)).at(-1)?.trim();
        this.failure = await this.facts({ index: i + 1, text: JSON.stringify(what).slice(0, 300), waited: `${(e as Error).message.split("\n")[0]}${wait ? ` (${wait.replace(/^-\s*/, "")})` : ""}`, elapsed: (Date.now() - at) / 1000, timeout: this.limit });
        const stuck = await this.wedged();
        const lines = [`✗ ${this.s.id} (${Math.round((Date.now() - t0) / 1000)}s) at step ${i + 1}${why ? ` (${why})` : ""}: ${JSON.stringify(what)}`, `  ${(e as Error).message.split("\n")[0]}`, ...(this.refused.length ? [`  ${this.wrote()}`] : []),
          // Why an action never happened, from Playwright's call log: what covered the element, or how it was
          // not yet clickable (a flake that said only "Timeout" hid its cause, PRONTO-122).
          ...[...new Set((e as Error).message.split("\n").filter((l) => /intercepts pointer events|not visible|not stable|not enabled|detached/.test(l)).map((l) => l.trim()))].slice(-3).map((l) => `  ${l}`),
          ...(this.slowed || stuck ? [`  ${stuck || "every page answered"}`] : []), ...took.slice(-12), ...navigationReport(this.actors.values(), failedAt).map((l) => `  ${l}`)];
        // A silent page answers nothing: asked for a picture or its row, it holds the report, and the
        // pass with it, for as long as Chrome keeps it (40 minutes on 2026-11-08, PRONTO-32; for ever
        // once its renderer crashed, PRONTO-738). The report asks it nothing, asks every other page
        // through `asked` (each answer bounded at 15 s), pauses a silent one to say where
        // its main thread is, and says what the runner already holds of each: its trail and its console.
        for (const a of this.actors.values()) {
          if (SHOTS) await this.asked(a, () => a.page.screenshot({ path: `${SHOTS}/failed-${this.s.id}-${a.key}.png` }), undefined);
          // The dialogs open over its page, which take every click outside them.
          const open = await this.asked<unknown>(a, () => a.page.evaluate(() => [...document.querySelectorAll("dialog[open]")].map((d) => d.id || d.getAttribute("data-pronto-ad") || d.className || "dialog")), "page gone");
          if (!this.silent.has(a.key)) lines.push(`  ${a.key}'s open dialogs: ${JSON.stringify(open)}`);
          if (hooks.report) {
            const said = await this.asked(a, () => hooks.report!(this, a).catch((x) => [`${a.key}'s report: ${(x as Error).message}`]), [] as string[]);
            lines.push(...said.map((l) => `  ${l}`));
          }
          if (this.unanswered.has(a.key)) lines.push(`  ${a.key}'s report: no answer in 15 s, the rest not asked`);
          if (this.silent.has(a.key)) lines.push(`  ${a.key}'s page: silent, asked nothing; its main thread was in:`, ...(await this.busyAt(a)).map((l) => `    ${l}`));
          lines.push(...a.trail.slice(-40).map((l) => "  " + l));
          lines.push(...a.consoles.slice(-15).map((l) => "  " + l));
        }
        await this.close(this.silent.size + this.unanswered.size > 0);
        return lines.join("\n");
      }
    }
    clearInterval(this.beat);
    // A page's boot may write after the last step passed: let each page go quiet, then ask again, and again once closed (a page's last words).
    // A page that holds a long read open (a live shape) never goes quiet: the wait is a grace of at most 10 s for a boot's late write, not a condition, so its timeout is no failure.
    if (this.readOnly) for (const a of this.actors.values()) await a.page.waitForLoadState("networkidle", { timeout: 10_000 }).catch(() => {});
    const off =(this.skipped.size ? `; steps behind ${[...this.skipped].sort().join(", ")} skipped, off here` : "") +
      (this.onHere.size ? `; steps for ${[...this.onHere].sort().join(", ")} off skipped, on here` : "");
    // The reports of the page errors still in flight come before the pages close, with the CPU throttle off so a throttled page answers: a page that does not
    // answer in the minute wedged() gives it is silent, and follows the stuck path below. Only a scenario whose every step passed settles them.
    // Bounded: a throttled page that loops answers nothing, not even the call that turns the throttle off.
    await Promise.race([this.heat(null), sleep(5)]);
    await Promise.all([...this.actors.values()].map((a) => this.flushPage(a.page)));
    // A page silent here is paused for where its main thread was, as a failing step's report does: a loop in the app's own code is never run again as a throttling wedge (`looped`).
    const where: string[] = [];
    for (const a of this.actors.values()) if (this.silent.has(a.key)) where.push(`  ${a.key}'s page: silent; its main thread was in:`, ...(await this.busyAt(a)).map((l) => `    ${l}`));
    // Passed only once its contexts closed: a page that stops answering after its last step fails it, named.
    const { open, rejected } = await this.close(this.silent.size > 0);
    // Every actor the scenario names is held to its declared errors, one that never opened a page too.
    this.missingErrors = this.provoked.missing(this.s.id, Object.entries(this.s.actors).map(([key, def]) => ({ key, declared: (def.expectPageErrors ?? []).map((t: string) => ({ message: declaredErrors([t], this.id)[0], required: declaredRequired(t, this.s.steps, this.skippedSteps, key) })) })), { passed: true, unknown: this.silent.size > 0 || this.crash });
    if (this.refused.length) return `✗ ${this.s.id} (${Math.round((Date.now() - t0) / 1000)}s): every step passed, but ${this.wrote()}`;
    // A page that crashed or went silent after the last step's answer fails it too: a crash is never a pass.
    if (this.crash || this.silent.size) return `✗ ${this.s.id} (${Math.round((Date.now() - t0) / 1000)}s): every step passed, but ${this.stuck}${where.length ? `\n${where.join("\n")}` : ""}`;
    if (open.length) return `✗ ${this.s.id} (${Math.round((Date.now() - t0) / 1000)}s): every step passed, but ${open.join(", ")}'s context did not close in 30 s (a page that stopped answering)`;
    // A close Playwright rejected is no close: the scenario fails, named, and is never recorded green.
    if (rejected.length) return `✗ ${this.s.id} (${Math.round((Date.now() - t0) / 1000)}s): every step passed, but ${rejected.join("; ")}`;
    console.log(`✓ ${this.s.id} (${Math.round((Date.now() - t0) / 1000)}s): ${this.s.accepts.join(", ")}${off}`);
    for (const l of navigationReport(this.actors.values())) console.log(`  ${l}`);
    return null;
  }
  // A silent page's scenario has its contexts closed without waiting on them: closing waits on its
  // pages, and a silent page never answers. The browser disposes of them. Any other close is bounded
  // too, as a page can stop answering after its last step passed.
  // Returns the actors whose close did not finish in 30 s (`open`) and those whose close Playwright rejected (`rejected`, each with its
  // error): the two are kept apart, and neither is a close that finished.
  async close(wedged = false): Promise<{ open: string[]; rejected: string[] }> {
    const open: string[] = [], rejected: string[] = [];
    for (const a of this.actors.values()) {
      const c = closing(a.ctx.close(), 30_000);
      if (wedged) continue;
      const r = await c;
      if (r.state === "timeout") open.push(a.key);
      else if (r.state === "rejected") rejected.push(`${a.key}'s context failed to close: ${r.error}`);
    }
    return { open, rejected };
  }
}

// At most `parallel` scenarios at once, the longest first, so the short ones fill in beside it.
// ONLY names some of them, comma-separated. A scenario that fails is never run again for its verdict: only a
// wedged renderer is (AGENTS.md); `flakes.retry` no longer runs anything (schema.cue).
const absentPass = Deno.env.get("ONLY_ABSENT") === "pass";
const picked = onlySelection(Deno.env.get("ONLY"), Object.values(spec.scenarios).map((s) => s.id), absentPass);
const only = picked.only;
// An ONLY id this tree lacks fails the run, unless ONLY_ABSENT=pass: release-cron's bisect runs ONLY=<the scenarios
// failing at the head> on older trees, where a scenario not yet written is rightly not run (release-cron's bisect no longer sets it: it decides before
// the check which named ids a tree has, and a tree without the scenario is a skip, never a good commit for it; a release run still sets it with an empty ONLY).
if (picked.fail) { console.error(`scenarios: ONLY names no scenario of this tree: ${picked.absent.join(", ")}`); Deno.exit(1); }
if (picked.absent.length) console.log(`scenarios: ONLY names no scenario of this tree (ONLY_ABSENT=pass): ${picked.absent.join(", ")}`);
const wanted = Object.values(spec.scenarios).filter((s) => !only || only.includes(s.id));
// A scenario that needs a stack's stand-in (`standin`: billing's for Stripe, a model's, or one that signs in
// with Google through the local broker's) runs where the stand-in is, not on a deployed app, whose broker is
// the real one: skipped there, not failed. A run that skips every scenario it was asked for has shown nothing.
const isDeployed = placeOf(new URL(URL_).hostname, false) === "deployed";
const needsStandIn = (s: Scenario) => !!s.standin || JSON.stringify(s.steps).includes('"google":');
const skipped = isDeployed ? wanted.filter(needsStandIn) : [];
for (const s of skipped) console.log(`- ${s.id}: skipped (needs a stack's stand-in; a laptop's or CI's stack only)`);
const runnable = wanted.filter((s) => !skipped.includes(s));
const unsafe = runnable.filter((s) => !s.production).map((s) => s.id);
if (onProduction && unsafe.length) throw new Error(`${URL_} is production: only scenarios marked production run there, not ${unsafe.join(", ")} (set ONLY)`);
// In the local gate, the ones green on these very inputs are cached and not run (scenarios/select.ts), the
// diff judging the app's client sources by the bytes of the assets they build (`select`).
const selection = select(import.meta.url, URL_, runnable, spec.select.client, { derived: spec.select.derived, inert: spec.select.inert, live: spec.select.live, outside: spec.select.outside });
await selection.verify(async (path) => {
  const res = await anon.fetch(new URL(path, URL_).href, { failOnStatusCode: false, maxRedirects: 0 });
  return res.status() !== 200 ? null : sha(await res.body());
});
const queue = [...selection.run].sort((x, y) => y.steps.length - x.steps.length);
if (wanted.length && !queue.length && !selection.cached.length) { console.log("scenarios: every one skipped, so nothing was shown"); Deno.exit(1); }
// A local stack's test rows are the app's to give (hooks.stackReady), once, before the first scenario that runs: only against this machine's own stack
// (scenarios/stack.ts), given its address, and a throw closes the browser first. Production and a deployed app are never given any.
if (queue.length && hooks.stackReady) {
  const asked = stackTarget(URL_, Deno.env, onProduction);
  if ("why" in asked) console.log(`stackReady not called: ${asked.why}`);
  else try { await hooks.stackReady(asked.target); } catch (e) { await closing(browser.close(), 30_000); throw e; }
}
// GPU detection (PRONTO-3814): when the app declares needsGpu and at least one queued scenario needs one, probe
// the browser's WebGL before the run loop. SCENARIOS_SOFTWARE_GL=skip leaves drawn scenarios out; without the env
// the run goes on, one log line saying what the browser has.
const gpuPolicySetting = gpuPolicy(Deno.env.get("SCENARIOS_SOFTWARE_GL"));
// PRONTO-3814: a rehearsal and a release hold every scenario of the pass, so a policy that leaves drawn ones out would end one
// green having shown none of them: skip is refused where SCENARIOS_QUEUE is set or the stack's priority says a release. The
// browser is already launched above (so it is closed here first, as a stackReady throw closes it), and no scenario has run yet.
if (gpuPolicySetting === "skip" && (Deno.env.get("SCENARIOS_QUEUE") !== undefined || Deno.env.get("STACK_PRIORITY") === "release")) {
  await closing(browser.close(), 30_000);
  throw new Error("SCENARIOS_SOFTWARE_GL=skip is refused in a rehearsal or a release run: those hold every scenario (PRONTO-3814)");
}
let gl: GL | null = null;
if (hooks.needsGpu && queue.length) {
  const anyNeedsGpu = queue.some((s) => hooks.needsGpu!(s));
  if (anyNeedsGpu) {
    // PRONTO-3814: the context is closed whatever the probe does, and a probe that throws or never answers fails open — the
    // run goes on saying what happened, and what it cannot know of the browser is taken as no software known.
    const ctx = await browser.newContext();
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      const page = await ctx.newPage();
      await page.goto("about:blank");
      const late = new Promise<GL>((_, reject) => { timer = setTimeout(() => reject(new Error("no WebGL answer in 30 s")), 30_000); });
      const probed: GL = await Promise.race([page.evaluate(PROBE) as Promise<GL>, late]);
      gl = probed;
      console.log(`scenarios: WebGL renderer ${probed.renderer} (${probed.software ? "software" : "hardware"})`);
      if (probed.software && gpuPolicySetting === "run") console.log("scenarios: drawn scenarios run in software here; SCENARIOS_SOFTWARE_GL=skip leaves them out");
    } catch (e) {
      gl = { software: false, renderer: "unknown" };
      console.log(`scenarios: the GPU probe failed (${e instanceof Error ? e.message : String(e)}): drawn scenarios run here (fail open)`);
    } finally {
      clearTimeout(timer);
      await ctx.close();
    }
  }
}
// SCENARIOS_QUEUE (the rehearsal's, tests/rehearse.ts): a folder this run shares with other runs of the same pass,
// each against its own stack. A scenario is run by the run that takes it first (an atomic mkdir of its id there);
// the others pass over it. So a lane whose own check ended helps a pass still going, and every scenario still runs
// once (PRONTO-37: the Premium lane sat idle ~500 s of the rehearsal's ~860 while lane 1 ran the pass alone).
const shared = Deno.env.get("SCENARIOS_QUEUE");
const take = (id: string) => { if (!shared) return true; try { Deno.mkdirSync(`${shared}/${id}`, { recursive: false }); return true; } catch (e) { if (e instanceof Deno.errors.AlreadyExists) return false; throw e; } };
const ran: string[] = [];
const failed: string[] = [];
let restartsBefore: Restart[] | string = "the pass had not begun";
// What each failed scenario's run saw when it failed (Run.failure), for the flake filed if it then passes alone.
const failures = new Map<string, Failure>();
// Scenarios left out because they need a GPU and the browser has none (PRONTO-3814).
const noGpu: string[] = [];
// The scenarios that name a `knownGap` and failed: said, kept failed in the record, never blocking (schema.cue knownGap).
const gapped = new Set<string>();
// Those that named a gap and passed: failed (strict), but nothing failed that a second run could clear, so never run again for the flake report.
const closedGaps = new Set<string>();
// The scenarios that failed on a page that stopped answering in the app's own code, or whose renderer crashed: not run
// again alone for the flake report.
const silentFails = new Set<string>();
const t0 = Date.now();
if (slow) console.log(`scenarios: ${gate ? "the scenarios marked slow" : "every scenario"}, every page with ${slow}`);
// Never more scenarios at once than the slot's claim pays for (PRONTO-3015): a rehearsal's lanes and a helper's weigh what they
// claimed from tests/slot.ts (STACK_CLAIM_WEIGHT), its stack takes 1 of it (weights.stack), and a running scenario with its pages
// keeps LANE_CORES busy. Measured 2026-12-06 (Bonk Chess, SLOW=1, headless shell 1228, claim 3, 8 scenarios, every 2 s): three
// lanes kept the Chromes at 2.9 cores, 0.97 a lane (7.6 processes on average, 11 at most), the whole tree at 3.3; the two lanes
// the cap leaves them kept 2.3, 1.16 a lane (6.7 processes, 9 at most), the tree at 2.6, inside the 3 claimed. A page not slowed
// spins less, so 1 holds for it as an upper bound.
const LANE_CORES = 1;
const claimedWeight = Deno.env.get("STACK_CLAIM_WEIGHT") === undefined ? undefined : Number(Deno.env.get("STACK_CLAIM_WEIGHT"));
const lanes = isDeployed ? spec.deployedParallel : lanesWithin(claimedWeight, 1, LANE_CORES, spec.parallel);
if (lanes < spec.parallel && !isDeployed) console.log(`scenarios: ${lanes} at once, not ${spec.parallel}: the claim weighs ${claimedWeight}`);
// Never two scenarios that share a name (`shares`) at once: they contend for something of the one stack (a clock a seek pairs at).
// The stack's restart counts as the pass begins, so a flake's report tells the restarts during it (flakes.ts restartsSince).
restartsBefore = await readRestarts();
await runShared(queue, Math.min(lanes, queue.length), async (s, beside) => {
  // GPU gate (PRONTO-3814): a scenario that needs a GPU on a software-only browser is left out when the policy says skip. It
  // goes before the claim, so an id left out is never claimed in SCENARIOS_QUEUE: a pass would then hold a scenario no run
  // was left to run, and the other lanes would pass it over (PRONTO-3814).
  const gpu = gpuOutcome(hooks.needsGpu?.(s) ?? false, gl, gpuPolicySetting);
  if (gpu.kind === "skip") { console.log(`- ${s.id}: not run here: ${gpu.why}`); noGpu.push(s.id); return; }
  if (!take(s.id)) return;
  ran.push(s.id);
  const neighbours = () => beside().map((x) => x.id);
  let r = new Run(s, neighbours), f = await r.run();
  // A throttled renderer's wedge is run again, twice at most, and said so. An unthrottled page that stopped
  // answering, one paused in the app's own loop, or a crashed renderer is never run again: it fails (AGENTS.md: a
  // flake is fixed at its cause; only a wedged browser is run again).
  for (let again = 0; r.stuck && r.slowed && !r.looped && !r.crash && again < 2; again++) { console.log(`↻ ${s.id}: ${r.stuck} (a throttled renderer's wedge), run again`); r = new Run(s, neighbours); f = await r.run(); }
  // A declared error that did not come counts from the last attempt only: an earlier attempt's throws never satisfy it.
  pageErrorEntries.push(...r.missingErrors);
  // A failure after every step passed has no step to name: its facts are taken as it is reported.
  if (f) failures.set(s.id, r.failure ?? await r.facts());
  if (r.crash || (r.silent.size > 0 && (!r.slowed || r.looped))) silentFails.add(s.id);
  // A known gap (scenarios/gap.ts) is honoured at hand only: a failure of the step it names, with the text it names, is said in full and does not block; any
  // other failure blocks, and a scenario that passes while naming one fails, so the line goes when the gap closes.
  const gap = gapOutcome(s.knownGap, f, gapHonoured(onProduction, isDeployed));
  if (s.knownGap && gap.kind === "none") console.log(`- ${s.id}: its known gap is not honoured here (${s.knownGap.why})`);
  if (gap.kind === "closed") { console.log(`✗ ${s.id}: ${gap.reason}`); failed.push(s.id); closedGaps.add(s.id); }
  else if (f) {
    console.log(gap.kind === "known" ? `${f}\n  known gap: ${gap.why}` : gap.kind === "blocks" ? `${f}\n  not the known gap: ${gap.reason}` : f);
    failed.push(s.id);
    if (gap.kind === "known") gapped.add(s.id);
  }
});
// PRONTO-3814: as every scenario left out for want of a stack's stand-in (above), a run that ran none for want of a GPU has
// shown nothing, and is no pass.
// It fails at the end, after the browser is closed and the verdict (its skips counted) is written.
const noneShown = ran.length === 0 && noGpu.length > 0;
if (noneShown) console.log(`scenarios: every one asked for was left out (not run here, need a GPU: ${noGpu.join(", ")}), so nothing was shown`);
// The flake report (schema.cue's `flakes`): each scenario that failed beside others, run again alone
// once the pass is over. One that passes alone flaked under load: it stays failed, and is said and filed.
const flaked: string[] = [];
const unmarked: unknown[] = [];
if (!shared && !isDeployed && flakeRerunAllowed(pageErrorEntries, spec.pageErrors?.reportOnly) && ran.length > 1) {
  for (const id of flakeCandidates(failed, gapped, closedGaps)) {
    if (silentFails.has(id)) { console.log(`✗ ${id}: a page stopped answering in the app's own code: not a flake, not run again`); continue; }
    const r = new Run(spec.scenarios[id]);
    if (await r.run()) { console.log(`✗ ${id} fails alone too: not a flake`); continue; }
    flaked.push(id);
    console.log(`⚠ ${id} flaked under load: failed beside ${Math.min(lanes, ran.length) - 1} others, passed run alone`);
    // A filing that failed (flakes.ts: the board refused, or a marker could not be written) is thrown after the report below, not before it.
    await fileFlake(id).catch((e) => unmarked.push(e));
  }
}
// Bounded: a context left to the browser may hold a renderer that never answers. A browser that does not close in 30 s, or whose close
// Playwright rejects, fails the run, and nothing is recorded green from it.
await anon.dispose();
const browserClosing = await closing(browser.close(), 30_000);
if (browserClosing.state === "timeout") console.log("✗ the browser did not close in 30 s: a page it held stopped answering");
if (browserClosing.state === "rejected") console.log(`✗ the browser failed to close: ${browserClosing.error}`);
const browserHung = browserClosing.state !== "closed";
// The failed set is settled before the record is written, and the record, the verdict and the summary all use it (verdict.ts settleRun):
// a scenario whose page threw, and every scenario of a browser that did not close, counts as failed in all three, and its old green record goes.
const pageSettled = settlePageErrors(pageErrorEntries, spec.pageErrors?.reportOnly);
const pageErrorIds = new Set(pageSettled.failedIds);
const { failedAll, green } = settleRun({ ran, failed, pageErrorIds: pageSettled.failedIds, pageErrors: pageSettled.blocking, browser: browserClosing });
// A run at hand whose flag server had none of its flags showed nothing behind them: no scenario of it is recorded green.
const noFlags = !flagsHid ? null : flagsAllAbsent([...flagsAsked], [...flagsAbsent], placeOf(new URL(URL_).hostname, onProduction));
if (noFlags) console.log(`${noFlags.fail ? "✗" : "⚠"} ${noFlags.say}`);
selection.commit(noFlags?.fail ? [] : green, [...failedAll]);
// What blocks: every failure but the known gaps', which are said apart.
const { blocking, knownGaps } = splitFailures(failedAll, gapped, pageErrorIds);
// The verdict as data (scenarios/verdict.ts), for a caller that must not parse the line below.
// Passed counts the scenarios this run ran and passed; those cached are counted apart, never as passed again.
// A verdict that cannot be written (a full disk) is said; a run that otherwise passed then exits 3, "no verdict",
// never 1, so a bisect (rehearse.ts) cannot blame a healthy commit for it (PRONTO-683).
let verdictUnwritten = false;
// A run that fails for its flag server has no verdict: its old one was removed at the start, and a caller that reads one (release-cron) then judges nothing.
if (verdictFile && !noFlags?.fail) try { writeVerdict(verdictFile, { passed: ran.length - failedAll.size, cached: selection.cached.length, byOtherLane: shared ? selection.run.length - ran.length - noGpu.length : 0, skipped: skipped.length + noGpu.length, failed: blocking.length, failedIds: blocking.sort(), knownGaps }); }
catch (e) { verdictUnwritten = true; console.error(`scenarios: the verdict could not be written to ${verdictFile}: ${e}`); }
console.log(`scenarios: ${ran.length - failedAll.size} passed (${selection.cached.length} cached${shared ? `, ${selection.run.length - ran.length - noGpu.length} run by another lane` : ""}${skipped.length ? `, ${skipped.length} skipped` : ""}${noGpu.length ? `, ${noGpu.length} not run here (need a GPU: ${noGpu.join(", ")})` : ""}), ${blocking.length} failed${knownGaps.length ? `, ${knownGaps.length} known gap${knownGaps.length > 1 ? "s" : ""} (${knownGaps.join(", ")})` : ""}, in ${Math.round((Date.now() - t0) / 1000)}s`);
if (pageSettled.printed) console.log(pageSettled.printed);
if (flaked.length) console.log(`flakes under load: ${flaked.join(", ")}`);
if (unmarked.length) throw new AggregateError(unmarked, `flake filing threw (the board refused, a marker not written, or git): ${unmarked.map(String).join("; ")}`);
if (blocking.length || pageSettled.blocking.length || browserHung || noneShown || noFlags?.fail) Deno.exit(1);
if (verdictUnwritten) Deno.exit(3);

// Files a flake once a week per scenario (a marker under ~/.cache/pronto/flakes/<app>); FLAKES_FILE=0 files none.
async function fileFlake(id: string) {
  if (Deno.env.get("FLAKES_FILE") === "0") return console.log(`  not filed (FLAKES_FILE=0)`);
  const app = spec.flakes.app ?? appName;
  const marks = `${Deno.env.get("HOME")}/.cache/pronto/flakes/${app}`, mark = `${marks}/${id}`;
  const at = (await Deno.stat(mark).catch(() => null))?.mtime?.getTime() ?? 0;
  if (Date.now() - at < 7 * 86400_000) return console.log(`  already filed (${mark})`);
  const top = await new Deno.Command("git", { args: ["rev-parse", "--show-toplevel"], cwd: here(".").pathname, stdout: "piped", stderr: "null" }).output();
  const head = await new Deno.Command("git", { args: ["rev-parse", "--short", "HEAD"], cwd: here(".").pathname, stdout: "piped", stderr: "null" }).output();
  const repo = new TextDecoder().decode(top.stdout).trim(), commit = new TextDecoder().decode(head.stdout).trim();
  const run = Deno.env.get("GITHUB_RUN_ID") ? `${Deno.env.get("GITHUB_SERVER_URL")}/${Deno.env.get("GITHUB_REPOSITORY")}/actions/runs/${Deno.env.get("GITHUB_RUN_ID")}` : "a local run";
  const [cmd, ...args] = spec.flakes.file;
  // A board that refuses is said and warned, then thrown (flakes.ts), and the runner throws it after its report: a flake
  // that is never filed is lost. The unwritten marker makes the next run try again.
  await file({
    id, cmd: cmd === "deno" ? Deno.execPath() : cmd, marks,
    // The title and the body, with what the failing run saw, are flakes.ts's.
    args: [...args, repo, "--app", app, "--bug", "true", "--priority", spec.flakes.priority],
    report: { ran: ran.length, commit, run, failure: failures.get(id) },
    env: { CLOUDSDK_ACTIVE_CONFIG_NAME: Deno.env.get("CLOUDSDK_ACTIVE_CONFIG_NAME") ?? "pronto" },
    github: !!Deno.env.get("GITHUB_ACTIONS"),
  });
}
