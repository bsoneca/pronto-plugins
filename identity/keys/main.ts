// The keys service's entry point (README.md, "The keys service"): Postgres under the handlers.
import { configFrom, type Db, keys, migrate, type Query } from "./keys.ts";

type Sql = {
  unsafe(text: string, params?: unknown[]): Promise<Record<string, unknown>[]>;
  begin<T>(fn: (tx: Sql) => Promise<T>): Promise<T>;
};

const run = (s: Sql): Query => async (text, params = []) => [...await s.unsafe(text, params)];

export const dbOver = (sql: Sql): Db => ({ query: run(sql), tx: (fn) => sql.begin((t) => fn(run(t))) });

if (import.meta.main) {
  const env = (name: string) => Deno.env.get(name);
  const cfg = configFrom(env);
  const url = env("DATABASE_URL");
  if (!url) throw new Error("DATABASE_URL is required");
  const timeout = Number(env("AUTH_STATEMENT_TIMEOUT_MS") || 0);
  if (!(timeout >= 0)) throw new Error(`AUTH_STATEMENT_TIMEOUT_MS is ${timeout}, not milliseconds`);
  const { default: postgres } = await import("./vendor/postgres.js");
  const sql = postgres(url, {
    max: 5,
    idle_timeout: 30,
    connect_timeout: 10,
    onnotice: () => {},
    ...(timeout > 0 ? { connection: { statement_timeout: timeout } } : {}),
  }) as unknown as Sql;
  const db = dbOver(sql);
  const local = ["local", "host"].includes(env("SAYT_PLATFORM") ?? "");
  const handler = keys(cfg, db);
  Deno.serve({ hostname: local ? "127.0.0.1" : "0.0.0.0", port: Number(env("KEYS_PORT") || env("PORT") || 8702) }, handler);
  // A launch at hand also listens on a unix socket, which the door asks over (keys_plugin.cue): no ports, no TIME_WAIT (PRONTO-4544).
  const socket = env("KEYS_SOCKET");
  if (socket) {
    // The socket's directory is the user's own and private (the path is predictable: another user could bind it first in a shared one).
    // keys makes it 0700 where it is missing; one that exists and is another user's refuses the start.
    const dirPath = socket.slice(0, socket.lastIndexOf("/") || 1);
    if (new TextEncoder().encode(socket).length > 103) throw new Error(`keys: ${socket} is too long for a unix socket (103 bytes)`);
    await Deno.mkdir(dirPath, { recursive: true, mode: 0o700 });
    let dir = await Deno.stat(dirPath);
    if (!dir.isDirectory || dir.uid !== Deno.uid()) throw new Error(`keys: ${dirPath} is not a directory of this user`);
    if (((dir.mode ?? 0) & 0o077) !== 0) {
      await Deno.chmod(dirPath, 0o700);
      dir = await Deno.stat(dirPath);
      if (((dir.mode ?? 0) & 0o077) !== 0) throw new Error(`keys: ${dirPath} is not private`);
    }
    // A stale socket of an earlier run is removed; any other failure stops the start.
    try {
      await Deno.remove(socket);
    } catch (e) {
      if (!(e instanceof Deno.errors.NotFound)) throw e;
    }
    Deno.serve({ path: socket }, handler);
  }
  // The table is made after the server is up, so a pod restarted while Postgres fails over still answers the door's
  // checks (/auth/door, /auth/keyguard, /auth/keyscope), which read no table; the key routes answer 500 until it is.
  const deadline = Date.now() + 5 * 60_000;
  for (let wait = 1000; ; wait = Math.min(wait * 2, 30000)) {
    try {
      await migrate(db, cfg);
      break;
    } catch (e) {
      const why = e instanceof Error ? e.message : String(e);
      // After about five minutes the failure is not a failover: the pod crash-loops where it is seen, not healthy and useless.
      if (Date.now() > deadline) {
        console.error(`keys: migrate still failing after 5 minutes, exiting: ${why}`);
        Deno.exit(1);
      }
      console.error(`keys: migrate failed, again in ${wait} ms: ${why}`);
      await new Promise((r) => setTimeout(r, wait));
    }
  }
}
