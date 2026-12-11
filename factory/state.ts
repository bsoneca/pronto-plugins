// The controller's side of the meter's attempt ledger (PRONTO-3374; the service is meter.ts, the facts meter.cue `attempts`): the run lock,
// the attempt's moves and its transcripts. `call` is one request to the meter's state API (substrate.ts sends it through the run's
// port-forward with a projected ServiceAccount token); the cases give it the state API's handler directly.
import { attemptMove, exitState, meter, transcriptNameOf } from "./meter.js";

export type StateCall = (method: string, path: string, body?: unknown | Uint8Array) => Promise<{ status: number; json: unknown; bytes?: Uint8Array }>;

export interface AttemptOpened {
  ok: true;
  n: number;
  /** An earlier attempt of the issue the meter ended because its controller had gone silent. */
  takenOver: number | null;
}
export interface AttemptRefused {
  ok: false;
  /** `held`: the issue has an attempt in progress. `error`: the meter refused it or could not be asked (fail closed). */
  why: "held" | "error";
  status: number | null;
  message: string;
}

export interface MoveFields {
  exit?: number;
  reason?: string | null;
  session?: string | null;
  pr?: number | null;
  head?: string | null;
  pushedHead?: string | null;
  claudeCostUsd?: number | null;
  claudeStarted?: number | null;
}

const errorMessage = (json: unknown): string => {
  const e = (json as { error?: { message?: string } } | null)?.error;
  return typeof e?.message === "string" ? e.message : "no reason given";
};
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

export class StateClient {
  /** The attempt this client holds, once `open` succeeded. */
  issue: string | null = null;
  n: number | null = null;
  /** What the meter last said the attempt is (`open` until a move). */
  state: string | null = null;
  private beat: number | null = null;

  /** Transcript files that were not stored (a refusal, a limit, an error): counted in the closing record. */
  dropped = 0;

  /** `onLost` is called once, with why, when a heartbeat learns the lock is gone (the meter ended the attempt: this run was silent too long, or it was
   * closed from outside): the run is to stop, since another run may hold the issue now. */
  constructor(private call: StateCall, private opts: { retries?: number; retryMs?: number; log?: (line: string) => void; onLost?: (why: string) => void } = {}) {}

  private log(line: string) {
    (this.opts.log ?? (() => {}))(line);
  }

  /** One call, tried again (a dead port-forward, a meter restarting) up to `retries` more times on a thrown error or a 5xx. */
  private async send(method: string, path: string, body?: unknown | Uint8Array) {
    const tries = (this.opts.retries ?? 2) + 1;
    let last: unknown;
    for (let i = 0; i < tries; i++) {
      try {
        const r = await this.call(method, path, body);
        if (r.status < 500) return r;
        last = new Error(`the meter answered ${r.status}`);
      } catch (e) {
        last = e;
      }
      if (i < tries - 1) await sleep((this.opts.retryMs ?? 1000) * (i + 1));
    }
    throw last;
  }

  /** The run lock: opens an attempt for the issue. Refused when the issue has one in progress, and when the meter cannot be asked (nothing starts without the lock). */
  async open(a: { issue: string; kind: "implement" | "fix" | "review" | "probe"; runId: string; capUsd: number }): Promise<AttemptOpened | AttemptRefused> {
    let r;
    try {
      r = await this.send("POST", "/v1/attempts", a);
    } catch (e) {
      return { ok: false, why: "error", status: null, message: `the attempt ledger cannot be reached: ${(e as Error).message}` };
    }
    if (r.status === 409) return { ok: false, why: "held", status: 409, message: errorMessage(r.json) };
    const j = r.json as { n?: number; takenOver?: number | null } | null;
    if ((r.status !== 201 && r.status !== 200) || typeof j?.n !== "number") return { ok: false, why: "error", status: r.status, message: `the meter refused the attempt (${r.status}): ${errorMessage(r.json)}` };
    this.issue = a.issue;
    this.n = j.n;
    this.state = "open";
    return { ok: true, n: j.n, takenOver: j.takenOver ?? null };
  }

  get held(): boolean {
    return this.n !== null && this.state !== null && !(meter.attempts.terminal as string[]).includes(this.state);
  }

  private path(tail = "") {
    if (this.issue === null || this.n === null) throw new Error("no attempt is open");
    return `/v1/attempts/${this.issue}/${this.n}${tail}`;
  }

  /** Records a move. A refusal the table gives (409) is returned, not thrown: `ok: false` with the state the meter holds (a retry of a move already made says ok). */
  async move(to: string, fields: MoveFields = {}): Promise<{ ok: boolean; state: string | null; message?: string }> {
    if (this.n === null) return { ok: false, state: null, message: "no attempt is open" };
    const local = attemptMove(this.state, to) as { ok: boolean };
    if (!local.ok && this.state !== to) return { ok: false, state: this.state, message: `an attempt cannot move from ${this.state} to ${to}` };
    let r;
    try {
      r = await this.send("POST", this.path("/transition"), { to, ...fields });
    } catch (e) {
      return { ok: false, state: this.state, message: (e as Error).message };
    }
    const state = (r.json as { state?: string } | null)?.state ?? null;
    if (r.status === 200) {
      this.state = to;
      return { ok: true, state: to };
    }
    if (r.status === 409 && state !== null) {
      this.state = state;
      return { ok: state === to, state, message: errorMessage(r.json) };
    }
    return { ok: false, state: this.state, message: `the meter answered ${r.status}: ${errorMessage(r.json)}` };
  }

  /**
   * Ends the attempt in the terminal state the exit code means (meter.cue `exitStates`), once: a second call is a no-op. The real exit is always what is
   * recorded; when the meter refuses or cannot take the move the exit means (the table has no such move from the state the client holds, or it failed after
   * its retries), the attempt is ended `failed` with the exit and the reason, so it never stays open. Files that were not stored are counted in the reason.
   */
  async close(exit: number, reason: string | null, fields: MoveFields = {}): Promise<{ ok: boolean; state: string | null; message?: string }> {
    this.stopHeartbeat();
    if (!this.held) return { ok: true, state: this.state };
    const to = exitState(exit) as string;
    let why = reason ?? (to === "closed" ? null : `exit ${exit}`);
    if (this.dropped > 0) why = `${why ?? "closed"}; ${this.dropped} transcript file(s) not stored`;
    const cut = (t: string | null) => (t === null ? null : t.slice(0, meter.attempts.fields.reason));
    let r = await this.move(to, { ...fields, exit, reason: cut(why) });
    if (!r.ok && this.held && to !== "failed") {
      const note = `${why ?? ""}${why ? "; " : ""}could not be recorded as ${to}: ${r.message ?? r.state}`;
      this.log(`attempt ${this.issue}/${this.n}: not closed as ${to}: ${r.message ?? r.state}; ending it failed`);
      r = await this.move("failed", { ...fields, exit, reason: cut(`exit ${exit}: ${note}`) });
    }
    if (!r.ok) this.log(`attempt ${this.issue}/${this.n}: not closed: ${r.message ?? r.state}`);
    return r;
  }

  /** A sign of life every `ms` while the run lives, so a controller that dies is told apart from one that is only slow (meter.cue `staleAfterS`). A 409 or 404 answer
   * means the lock is gone: `onLost` is called once and the beat stops. */
  startHeartbeat(ms: number) {
    if (this.beat !== null || this.n === null) return;
    this.beat = setInterval(() => {
      this.send("POST", this.path("/heartbeat")).then((r) => {
        if ((r.status === 409 || r.status === 404) && this.beat !== null) {
          this.stopHeartbeat();
          const why = `the attempt's lock is gone (${r.status}): ${errorMessage(r.json)}`;
          this.log(why);
          this.opts.onLost?.(why);
        }
      }).catch(() => {});
    }, ms) as unknown as number;
  }

  stopHeartbeat() {
    if (this.beat !== null) clearInterval(this.beat);
    this.beat = null;
  }

  /** Stores one file of the run's transcripts; false (logged) when the meter refuses it or cannot be reached: a lost transcript never fails a run. */
  async putTranscript(rel: string, bytes: Uint8Array): Promise<boolean> {
    const name = transcriptNameOf(rel) as string | null;
    if (name === null) {
      this.log(`transcript ${rel}: no valid name; not uploaded`);
      this.dropped++;
      return false;
    }
    try {
      const r = await this.send("PUT", this.path(`/transcripts/${name}`), bytes);
      if (r.status === 200 || r.status === 201) return true;
      this.log(`transcript ${name}: the meter answered ${r.status}: ${errorMessage(r.json)}`);
    } catch (e) {
      this.log(`transcript ${name}: not uploaded: ${(e as Error).message}`);
    }
    this.dropped++;
    return false;
  }

  async getTranscript(name: string): Promise<Uint8Array | null> {
    const r = await this.send("GET", this.path(`/transcripts/${name}`));
    return r.status === 200 ? (r.bytes ?? null) : null;
  }
}
