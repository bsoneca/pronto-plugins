// PRONTO-1645: a broker waits for its database at start instead of exiting on the first refused connect.
import { connectWithRetry, notConnected, waitForDatabase } from "./connect_retry.ts";
import { PostgresStore } from "./store.ts";

function assertEquals(a: unknown, b: unknown, m = "") {
  if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m} expected ${JSON.stringify(b)}, got ${JSON.stringify(a)}`);
}
const refused = () => Object.assign(new Error("connect ECONNREFUSED 127.0.0.1:5432"), { code: "ECONNREFUSED" });

/** A clock the sleeps advance, so a minute's budget takes no time. */
function clock() {
  let t = 0;
  return { now: () => t, sleep: (ms: number) => { t += ms; return Promise.resolve(); }, waited: () => t };
}

Deno.test("a database that refuses N times then accepts is connected to, each refusal said", async () => {
  const c = clock(), said: string[] = [];
  let calls = 0;
  const got = await connectWithRetry(() => (++calls <= 3 ? Promise.reject(refused()) : Promise.resolve("up")), { ...c, log: (l) => said.push(l) });
  assertEquals(got, "up");
  assertEquals(calls, 4);
  assertEquals(said.length, 3, "one line a refusal");
  assertEquals(c.waited(), 250 + 500 + 1000, "the wait doubles");
});

Deno.test("a database that never accepts rejects with its last error once the budget is spent", async () => {
  const c = clock();
  let calls = 0;
  let error = "";
  try {
    await connectWithRetry(() => { calls++; return Promise.reject(refused()); }, { ...c, log: () => {} });
  } catch (e) {
    error = (e as Error).message;
  }
  assertEquals(error, "connect ECONNREFUSED 127.0.0.1:5432");
  assertEquals(calls > 5 && c.waited() <= 45_000, true, `tried ${calls} times over ${c.waited()} ms`);
});

Deno.test("only a connection that did not happen is retried: an answer from the database fails at once", async () => {
  for (const e of [new Error("relation \"broker_kv\" does not exist"), Object.assign(new Error("password authentication failed"), { code: "28P01" }), "plain", null]) {
    const c = clock();
    let calls = 0;
    let failed = false;
    try {
      await connectWithRetry(() => { calls++; return Promise.reject(e); }, { ...c, log: () => {} });
    } catch { failed = true; }
    assertEquals([failed, calls, c.waited()], [true, 1, 0], String(e));
  }
});

Deno.test("what counts as not connected: refused, reset, a restarting Postgres (57P03), an unresolvable Service, postgres.js's CONNECTION_* and CONNECT_TIMEOUT, Deno's refusal, and a cause of one", () => {
  for (const e of [refused(), { code: "CONNECTION_CLOSED" }, { code: "CONNECTION_ENDED" }, { code: "CONNECT_TIMEOUT" }, { code: "ECONNRESET" }, { code: "57P03" }, { code: "ENOTFOUND" }, { code: "EAI_AGAIN" }, new Error("failed to lookup address information: Name or service not known"), new Error("the database system is starting up"), Object.assign(new Error("x"), { name: "ConnectionRefused" }), new Error("Connection refused (os error 111)"), new Error("wrapped", { cause: refused() })]) {
    assertEquals(notConnected(e), true, JSON.stringify(e));
  }
  for (const e of [new Error("syntax error"), { code: "42P01" }, { code: "28P01" }, undefined, "ECONNREFUSED"]) assertEquals(notConnected(e), false, JSON.stringify(e));
});

Deno.test("waitForDatabase asks SELECT 1 until it is answered", async () => {
  const asked: string[] = [];
  let n = 0;
  await waitForDatabase({ unsafe: (text) => { asked.push(text); return ++n < 3 ? Promise.reject(refused()) : Promise.resolve([]); } }, { ...clock(), log: () => {} });
  assertEquals(asked, ["SELECT 1", "SELECT 1", "SELECT 1"]);
});

Deno.test("the store connects through the same wait: a refused port is tried again, then fails once the budget ends", async () => {
  const said: string[] = [];
  let error = "";
  try {
    // 127.0.0.1:1 refuses at once, as a database that is not up yet does.
    await PostgresStore.connect("postgres://u:p@127.0.0.1:1/db", { budgetMs: 700, firstMs: 100, log: (l) => said.push(l) });
  } catch (e) {
    error = (e as Error).message;
  }
  assertEquals(error.length > 0, true, "it fails in the end");
  assertEquals(said.length >= 2, true, `each refused attempt is said: ${said.length}`);
});

Deno.test("the two brokers hold the same copy of the helper", async () => {
  const mine = await Deno.readTextFile(new URL("./connect_retry.ts", import.meta.url));
  const other = await Deno.readTextFile(new URL("../../billing/broker/connect_retry.ts", import.meta.url));
  assertEquals(mine === other, true, "identity/broker/connect_retry.ts and billing/broker/connect_retry.ts differ");
});

Deno.test("a restarting Postgres (FATAL 57P03) is waited for, and the budget is inside the startupProbe's minute", async () => {
  const c = clock();
  let calls = 0;
  const got = await connectWithRetry(() => (++calls <= 2 ? Promise.reject(Object.assign(new Error("the database system is starting up"), { code: "57P03" })) : Promise.resolve("up")), { ...c, log: () => {} });
  assertEquals([got, calls], ["up", 3]);
  const never = clock();
  try {
    await connectWithRetry(() => Promise.reject(Object.assign(new Error("starting up"), { code: "57P03" })), { ...never, log: () => {} });
  } catch { /* the budget ended */ }
  assertEquals(never.waited() <= 45_000 && never.waited() > 30_000, true, `waited ${never.waited()} ms`);
});
