// Waiting for the database at start (PRONTO-1645). A broker's first query meets a database that is not accepting yet (a rollout that
// starts the broker beside its database, a Postgres that is restarting): the connect fails with ECONNREFUSED or one of postgres.js's
// CONNECTION_* errors, and a broker that exits 1 on it crash-loops until the database is there, which counts as restarts the alerts watch.
// So the first query is retried with a backoff for 45 s (the startupProbe's minute holds it), each attempt said. Only a connection that did not happen is retried: a
// query the database answered with an error (a missing table, a refused login) is an answer, and fails at once.
//
// identity/broker/connect_retry.ts and billing/broker/connect_retry.ts are the same file (each broker's image holds its own folder); a test of each holds them equal.

export type Retry = {
  /** How long to keep trying, in ms (default 45 s: inside the startupProbe's minute (metal.nu), which also holds Deno's start and an attempt's own 10 s connect timeout). */
  budgetMs?: number;
  /** The first wait, in ms; it doubles to a cap of 5 s (default 250). */
  firstMs?: number;
  sleep?: (ms: number) => Promise<void>;
  now?: () => number;
  log?: (line: string) => void;
};

/** Whether the error is a connection that did not happen (the database is not accepting yet), not an answer from it. */
export function notConnected(e: unknown): boolean {
  const err = e as { code?: unknown; name?: unknown; message?: unknown; cause?: unknown } | null;
  if (err === null || typeof err !== "object") return false;
  const code = typeof err.code === "string" ? err.code : "";
  // 57P03: a Postgres that is restarting accepts the TCP connection and then says FATAL cannot_connect_now. ENOTFOUND and EAI_AGAIN: the database's Service is not resolvable yet.
  if (code === "ECONNREFUSED" || code === "ECONNRESET" || code.startsWith("CONNECTION_") || code === "CONNECT_TIMEOUT" || code === "57P03" || code === "ENOTFOUND" || code === "EAI_AGAIN") return true;
  if (err.name === "ConnectionRefused" || err.name === "ConnectionReset") return true;
  if (/ECONNREFUSED|Connection refused|failed to lookup address|getaddrinfo|dns error|the database system is (starting up|not yet accepting)/i.test(String(err.message ?? ""))) return true;
  return err.cause !== undefined && err.cause !== e && notConnected(err.cause);
}

/** `connect` run until it succeeds or the budget ends: a failure that is not a missing connection is thrown at once, the last one after the budget. */
export async function connectWithRetry<T>(connect: () => Promise<T>, retry: Retry = {}): Promise<T> {
  const budget = retry.budgetMs ?? 45_000;
  const sleep = retry.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  const now = retry.now ?? Date.now;
  const log = retry.log ?? ((line: string) => console.error(line));
  const started = now();
  let wait = retry.firstMs ?? 250;
  for (let attempt = 1;; attempt++) {
    try {
      return await connect();
    } catch (e) {
      if (!notConnected(e)) throw e;
      const spent = now() - started;
      if (spent + wait > budget) throw e;
      log(`database not reachable (attempt ${attempt}: ${e instanceof Error ? e.message : String(e)}); trying again in ${wait} ms`);
      await sleep(wait);
      wait = Math.min(wait * 2, 5000);
    }
  }
}

/** The database's first answer waited for: `SELECT 1`, retried as above. */
export function waitForDatabase(sql: { unsafe(text: string): Promise<unknown> }, retry: Retry = {}): Promise<unknown> {
  return connectWithRetry(() => sql.unsafe("SELECT 1"), retry);
}
