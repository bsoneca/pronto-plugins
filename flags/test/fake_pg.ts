// A stand-in for the `psql -X -q -At -v ON_ERROR_STOP=1` an app's flagsLive.database names, over a real PostgreSQL engine (PGlite)
// kept in a directory, so live_test.nu's push-level cases run the real pronto_flags.put_both (flags_plugin.cue's flagd.sql) and
// upstream's store (UPSTREAM_STORE_SQL, else the stand-in test/standin.ts) rather than a log of the SQL sent.
//   fake_pg.ts <dir> init <file.sql>...   a fresh database: the roles, each file in order (flagd.sql, then upstream's store)
//   fake_pg.ts <dir> exec <file.sql>...   a release's replay of the migration over the database
//   fake_pg.ts <dir> seed <doc.json>      what a release's seed() leaves: upstream's definitions of the document, then every flag pinned
//   fake_pg.ts <dir> query <sql>          one statement, its rows printed as psql -At prints them
//   fake_pg.ts <dir>                      the psql stand-in: SQL on stdin, one statement a line (as live.nu sends it)
// The psql stand-in prints a SELECT's rows to stdout, a WARNING or ERROR to stderr as psql does, and stops at the first error with
// exit 3 (ON_ERROR_STOP), the database as it was (an open transaction is rolled back at exit). Switches, from the environment:
//   FAKE_PG_FAIL_WRITE=1  fails a block that commits (a write; a preflight rolls back and is not touched), running none of it
//   FAKE_PG_EXIT_ZERO=1   a failure still exits 0, as psql does with no ON_ERROR_STOP: the rows printed so far are all there is
//   FAKE_PG_FAIL_WRITE_AFTER=k  the first k blocks that commit succeed (counted in <dir>.commits), the later ones fail
//   FAKE_PG_FAIL_CHECK=1  fails a block that rolls back (a preflight)
import { PGlite } from "npm:@electric-sql/pglite@0.3.7";
import { EVALUATE, MECHA_STUBS, ROLES, STANDIN } from "./standin.ts";

const [dir, action, ...rest] = Deno.args;
const warn = (m: string) => console.error(`WARNING:  ${m}`);
const pg = new PGlite(dir);
const notice = { onNotice: (n: { severity: string; message: string }) => { if (!n.message.startsWith("#")) warn(n.message); } } as never;
await pg.waitReady;
const show = (rows: Record<string, unknown>[]) => {
  for (const r of rows) console.log(Object.values(r).map((v) => v === null ? "" : typeof v === "object" ? JSON.stringify(v) : String(v)).join("|"));
};

if (action === "init") {
  await pg.exec(ROLES);
  for (const f of rest) await pg.exec(await Deno.readTextFile(f));
  const store = Deno.env.get("UPSTREAM_STORE_SQL");
  await pg.exec(store ? `${MECHA_STUBS}\n${await Deno.readTextFile(store)}\n${EVALUATE}` : `${STANDIN}\n${EVALUATE}`);
} else if (action === "exec") {
  for (const f of rest) await pg.exec(await Deno.readTextFile(f));
} else if (action === "seed") {
  const doc = JSON.parse(await Deno.readTextFile(rest[0]));
  const defaults = Object.fromEntries(Object.entries(doc.flags as Record<string, { defaultVariant: string }>).map(([k, f]) => [k, f.defaultVariant]));
  await pg.query("SELECT pronto_flags.seed('r1', $1::jsonb, $2::jsonb)", [JSON.stringify(doc), JSON.stringify(defaults)]);
  await pg.exec(`DO $x$ BEGIN
    PERFORM pronto_flags.sync_upstream(l.doc, l.host, false, false, '{}'::jsonb) FROM pronto_flags.live l;
  END $x$`);
} else if (action === "query") {
  show((await pg.query<Record<string, unknown>>(rest[0])).rows);
} else {
  const input = await new Response(Deno.stdin.readable).text();
  const lines = input.split("\n").filter((l) => l.trim() !== "");
  const exitZero = Deno.env.get("FAKE_PG_EXIT_ZERO") === "1";
  const commits = lines.some((l) => l.trim() === "COMMIT;");
  const rollsBack = lines.some((l) => l.trim() === "ROLLBACK;");
  let failure = "";
  if (commits && Deno.env.get("FAKE_PG_FAIL_WRITE") === "1") failure = "the database refused this write";
  const after = Deno.env.get("FAKE_PG_FAIL_WRITE_AFTER");
  if (commits && after !== undefined) {
    const file = `${dir}.commits`;
    const n = await Deno.readTextFile(file).then((t) => Number(t), () => 0);
    if (n >= Number(after)) failure = "the database refused this write";
    else await Deno.writeTextFile(file, String(n + 1));
  }
  if (rollsBack && Deno.env.get("FAKE_PG_FAIL_CHECK") === "1") failure = "the database refused this check";
  let aborted = false;
  if (failure) { console.error(`ERROR:  ${failure}`); aborted = true; }
  for (const l of failure ? [] : lines) {
    try {
      const rs = await pg.exec(l, notice);
      for (const r of rs) show(r.rows as Record<string, unknown>[]);
    } catch (e) {
      console.error(`ERROR:  ${(e as Error).message}`);
      aborted = true;
      if (!exitZero) break;
    }
  }
  if (aborted) await pg.exec("ROLLBACK").catch(() => {});
  await pg.close();
  Deno.exit(aborted && !exitZero ? 3 : 0);
}
await pg.close();
