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
  await migrate(db, cfg);
  const local = ["local", "host"].includes(env("SAYT_PLATFORM") ?? "");
  const handler = keys(cfg, db);
  Deno.serve({ hostname: local ? "127.0.0.1" : "0.0.0.0", port: Number(env("KEYS_PORT") || env("PORT") || 8702) }, handler);
  // A launch at hand also listens on a unix socket, which the door asks over (keys_plugin.cue): no ports, no TIME_WAIT (PRONTO-4544).
  const socket = env("KEYS_SOCKET");
  if (socket) {
    // Only the user's own private directory may hold it (the path is predictable): another user could bind it first in a shared one.
    const dir = await Deno.stat(socket.slice(0, socket.lastIndexOf("/") || 1));
    if (!dir.isDirectory || dir.uid !== Deno.uid() || ((dir.mode ?? 0) & 0o077) !== 0) {
      throw new Error(`keys: ${socket} is not in a private directory of this user: set TMPDIR to one (mode 0700)`);
    }
    // A stale socket of an earlier run is removed; any other failure stops the start.
    try {
      await Deno.remove(socket);
    } catch (e) {
      if (!(e instanceof Deno.errors.NotFound)) throw e;
    }
    Deno.serve({ path: socket }, handler);
  }
}
