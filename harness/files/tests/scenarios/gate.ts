// Whether a scenario's step runs here, asked in this order: its place first (`on`: a step for production
// alone, or for a stack at hand alone), then a run whose blobs take no writes (`blobs`), then a value an earlier step kept (`ifKept`), then its flags
// (`unless`, `flag`, `with`), so a step for another place never asks the door anything on its behalf: a
// production flip's run sends no OFREP request for a local step. `flagOn` is the run's own question
// to the door. `flip` is the flag a flip tests (FLAG, with FLAGS_TESTER): its steps run, and the
// runner checks it for the tester itself. At hand is a stack on this machine (`placeOf`): a deployed preview is neither
// (PRONTO-873: a database step there would fail the run).
export type Place = "production" | "local" | "deployed";
// Where a run is, from the host it reaches the app at: production, a stack at hand (only localhost, *.localhost, 127.0.0.1 and [::1]: the
// names a stack on this machine is reached by), or deployed, which is everything else: a dotted name, a public address, any bare name, a name
// with a trailing dot. Asked by three callers (scenarios.ts: a step's `on`, the deployed-app skip, and the database step through `databaseRefusal`);
// stack.ts's `stackTarget` and the Android terminal's scenarios keep rules of their own. A Docker check-online run reaches its app at a bare name
// (`caddy`), so it is deployed here: its `on: "local"` steps and stand-in scenarios are skipped and it uses the deployed lane count.
export const placeOf = (hostname: string, onProduction: boolean): Place =>
  onProduction ? "production" : /^(localhost|127\.0\.0\.1|\[::1\])$|\.localhost$/.test(hostname) ? "local" : "deployed";
// Why a database step may not run against `url`, or undefined where it may: only at hand. The step writes to this machine's postgres
// (127.0.0.1, the slot's DATABASE_PG_PORT, which the runner demands next), never to the host named here.
export const databaseRefusal = (url: string, onProduction: boolean): string | undefined =>
  placeOf(new URL(url).hostname, onProduction) === "local" ? undefined : `a database step runs at hand, not against ${url}`;
// The environment of the database step's psql: the parent's, less what overrides PGHOST (a service file entry, a numeric address), plus the stack's own
// connection, so the step reaches 127.0.0.1 and nothing else.
export const psqlEnv = (inherited: Record<string, string>, port: string, db: string, password: string): Record<string, string> => {
  const { PGSERVICE: _s, PGSERVICEFILE: _f, PGHOSTADDR: _a, ...rest } = inherited;
  return { ...rest, PGHOST: "127.0.0.1", PGPORT: port, PGUSER: "postgres", PGPASSWORD: password, PGDATABASE: db };
};
export type Gated = { on?: "production" | "local"; blobs?: "write"; ifKept?: string; unless?: string; flag?: string; with?: string };
export type Here = { place: Place; kept: (name: string) => string | undefined; flip?: string; blobsReadOnly?: boolean };
export type Gate = { run: boolean; flip?: boolean; onHere?: string; off?: string; also?: string };

// `with` is a second flag the step needs on beside `flag` (PRONTO-1688: a flow that two flags both make possible, such as
// a trial's return, which needs the trial and its return flag): skipped where it is off, and asked after `flag`, so a flip's
// own flag still decides first. A flip tests `flag` alone: `with` is asked of the door as it is, never forced on.
// A step skipped for `with` names `flag` too (`also`), so a push of `flag` whose steps all sat behind a `with` that is off
// reads as vacuous (flags/live.nu), never as a pass.

export async function stepGate(st: Gated, here: Here, flagOn: (flag: string) => Promise<boolean>): Promise<Gate> {
  if (st.on === "production" && here.place !== "production") return { run: false };
  if (st.on === "local" && here.place !== "local") return { run: false };
  // A step that writes the blob plane (`blobs: "write"`) is for a run whose blob plane takes writes: the rc preview's is production's bucket, read-only by design.
  // It is named (`off`), so the run's log counts it as it counts a flag skip: "steps behind blobs:read skipped, off here".
  if (st.blobs === "write" && here.blobsReadOnly) return { run: false, off: "blobs:read" };
  if (st.ifKept && ["", "undefined", "null"].includes(here.kept(st.ifKept) ?? "")) return { run: false };
  // A step for the app as it is with a flag off (`unless`): skipped where the flag is on, as the flag's own steps are where it is off.
  if (st.unless !== undefined && await flagOn(st.unless)) return { run: false, onHere: st.unless };
  const flipping = here.flip !== undefined && st.flag !== undefined && st.flag === here.flip;
  if (!flipping && st.flag !== undefined && !(await flagOn(st.flag))) return { run: false, off: st.flag };
  if (st.with !== undefined && !(await flagOn(st.with))) return { run: false, off: st.with, also: st.flag };
  return flipping ? { run: true, flip: true } : { run: true };
}

// A flag as OFREP answers it (flagd). Off is read from two answers only: a 404 whose JSON body names
// FLAG_NOT_FOUND (the node lacks the flag), and a 2xx whose reason is DISABLED or whose value is false. DISABLED
// wins over the value: a disabled flag with value true is off. Otherwise a boolean value is the flag's. Everything else (a 5xx, an HTML 404 from a broken /ofrep, a body that is no
// JSON, any other status) is a door that did not answer, and throws.
export function ofrepFlag(status: number, body: any): boolean {
  const json = body !== null && typeof body === "object";
  if (ofrepAbsent(status, body)) return false;
  if (json && status >= 200 && status < 300) {
    if (body.reason === "DISABLED") return false;
    if (typeof body.value === "boolean") return body.value;
  }
  throw new Error(`${status} ${JSON.stringify(body)}`);
}

// An answer that says the flag server does not have the flag at all (ofrepFlag reads it as off).
export const ofrepAbsent = (status: number, body: any): boolean =>
  body !== null && typeof body === "object" && status === 404 && body.errorCode === "FLAG_NOT_FOUND";

// A flag server that has none of the flags a run asked for is a flag server with no flags loaded: the steps behind those flags
// are skipped and the run can pass having tested nothing. Said when every flag asked for was not found; one flag missing among
// others found is a node that lacks it, and the run goes on as before. A run that asked for no flag says nothing. The caller
// asks it only of a run that skipped a step for an absent flag: a flag only a server has (client: false) is never found by the
// door, and a run that asks only for it through `unless` skipped nothing.
// Only a stack at hand fails on it: a plain flag push writes a new flag to production and a release does not, so a release's
// own production run can find every flag it names not yet pushed, and a release is never held for a feature. Where the run is
// deployed or on production, the same sentence is a warning (`fail: false`) and the run's verdict and green records stand.
export function flagsAllAbsent(asked: string[], absent: string[], place: Place): { say: string; fail: boolean } | null {
  if (!asked.length || !asked.every((f) => absent.includes(f))) return null;
  const say = `the flag server has none of the ${asked.length} flag${asked.length > 1 ? "s" : ""} this run asked for (${asked.join(", ")}): it answers FLAG_NOT_FOUND for each, so the steps behind them were skipped and what they test was not shown. Load the app's flags into it`;
  return place === "local" ? { say, fail: true } : { say, fail: false };
}

// What a read-only production page may send (PRONTO-419): `pass` a read, and a flag's anonymous evaluation (schema.cue's
// #OfrepEvaluation: a POST to the door's own /ofrep/v1/evaluate/flags/<name>); `refuse` a write to the app's own /auth/ or /crud/, aborted
// and failing the run, since a page that needs one to show its feature is no read; `abort` any other write (a beacon: analytics, errors, a
// third party), aborted and ignored.
function evaluationBody(body: string | null): boolean {
  if (!body) return true;
  try {
    const b = JSON.parse(body);
    const ok = (o: unknown, keys: string[]) => !!o && typeof o === "object" && !Array.isArray(o) && Object.keys(o).every((k) => keys.includes(k));
    return ok(b, ["context"]) && (b.context === undefined || (ok(b.context, ["targetingKey"]) && (b.context.targetingKey === undefined || typeof b.context.targetingKey === "string")));
  } catch { return false; }
}
export type Sent ="pass" | "abort" | "refuse";
// A flag's evaluation is, as schema.cue's #OfrepEvaluation has it, with no query and a body that is at most {context: {targetingKey?}}.
export function sentOf(method: string, own: boolean, pathname: string, search = "", body: string | null = null): Sent {
  if (["GET", "HEAD", "OPTIONS"].includes(method)) return "pass";
  if (method === "POST" && own && search === "" && /^\/ofrep\/v1\/evaluate\/flags\/[A-Za-z0-9_-]+$/.test(pathname) && evaluationBody(body)) return "pass";
  return own && /^\/(auth|crud)\//.test(pathname) ? "refuse" : "abort";
}

// The address an `open` step takes the browser to: a path of the app or a web address, never another scheme, and on
// production only the app's own origin, so a scenario cannot point the runner's browser at a local file or another site
// (Codex security P1 on bsoneca/pronto#1722). Every step that navigates by an address takes it through here: `open`, `revisit`, `rush`.
export function openHref(to: string, base: string, production: boolean): string {
  const href = new URL(to, base);
  if (href.protocol !== "http:" && href.protocol !== "https:") throw new Error(`open: ${to} is not an http(s) address`);
  if (production && href.origin !== new URL(base).origin) throw new Error(`open: ${to} is not on the app's origin, the only one a production scenario may open`);
  return href.href;
}
