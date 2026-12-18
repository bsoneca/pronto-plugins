// The flags in an app's database (flags_plugin.cue's flagd.sql) on PGlite: pronto_flags.flag_on()
// answers as flagd does for the document put() wrote and the host it is served at (its default, its local
// value at hand, its accounts, a push's canary for the testers), off for a flag the document lacks or with
// no document; a test database (the marker pronto_flags.at_hand) holds the baked flags at hand's host, and
// a replay over either changes nothing else. cue comes from PATH, as the plugins tree pins it.
import { PGlite } from "npm:@electric-sql/pglite@0.3.7";
import { EVALUATE, MECHA_STUBS, ROLES, STANDIN } from "./test/standin.ts";

const eq = (a: unknown, b: unknown, m: string) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m}: expected ${JSON.stringify(b)}, got ${JSON.stringify(a)}`); };
const dec = new TextDecoder();

const SPEC = `
flags: {
  premium: {default: false, local: true, accounts: ["0b0b0b0b-0000-4000-8000-000000000001"]}
  ads: {default: true, local: false}
  banner: {default: "off", local: "on"}
  quiet: {default: false}
}
`;
const ME = "0b0b0b0b-0000-4000-8000-000000000001";
const TESTER = "0b0b0b0b-0000-4000-8000-0000000000aa";
const OTHER = "0b0b0b0b-0000-4000-8000-0000000000ff";

async function exported(spec: string, expr: string) {
  const dir = await Deno.makeTempDir();
  await Deno.writeTextFile(`${dir}/program.cue`, "package shop\n");
  const inst = await new Deno.Command(Deno.execPath(), { args: ["run", "--no-config", "--allow-read", "--allow-write", new URL("./install.ts", import.meta.url).pathname, dir] }).output();
  if (!inst.success) throw new Error(dec.decode(inst.stderr));
  await Deno.writeTextFile(`${dir}/flags_spec.cue`, `package shop\n${spec}`);
  const out = await new Deno.Command("cue", { args: ["export", `${dir}/flags_plugin.cue`, `${dir}/flags_spec.cue`, "-e", expr, "--out", "json"] }).output();
  await Deno.remove(dir, { recursive: true });
  if (!out.success) throw new Error(`cue export -e ${expr}: ${dec.decode(out.stderr)}`);
  return JSON.parse(dec.decode(out.stdout));
}

async function db(sql: string, atHand: boolean) {
  const pg = new PGlite();
  if (atHand) {
    // As an app's fixture does on a fresh database: the migration, then the marker and the fill.
    await pg.exec(sql);
    await pg.exec("INSERT INTO pronto_flags.at_hand DEFAULT VALUES ON CONFLICT DO NOTHING; SELECT pronto_flags.fill_local();");
  } else await pg.exec(sql);
  return pg;
}
const on = async (pg: PGlite, flag: string, player: string | null = null) =>
  (await pg.query<{ v: boolean }>("SELECT pronto_flags.flag_on($1, $2::uuid) AS v", [flag, player])).rows[0].v;
const value = async (pg: PGlite, flag: string, player: string | null = null) =>
  (await pg.query<{ v: unknown }>("SELECT pronto_flags.flag_value($1, $2::uuid) AS v", [flag, player])).rows[0].v;
const put = (pg: PGlite, doc: unknown, host: string) => pg.query("SELECT pronto_flags.put($1::jsonb, $2)", [JSON.stringify(doc), host]);

Deno.test("a database without a document, or without the flag, reads every flag as off", async () => {
  const pg = await db(await exported(SPEC, "flagd.sql"), false);
  eq((await pg.query("SELECT host FROM pronto_flags.live")).rows, [], "no flagsLive.database: no seed");
  eq(await on(pg, "ads"), false, "no document: a flag on by default is off");
  eq(await value(pg, "banner"), null, "no document: no value");
  await put(pg, await exported(SPEC, "flagd.document"), "bonk.example");
  eq(await on(pg, "nope"), false, "a flag the document lacks");
  await pg.close();
});

Deno.test("released: each flag's default, and its accounts' local value", async () => {
  const pg = await db(await exported(SPEC, "flagd.sql"), false);
  await put(pg, await exported(SPEC, "flagd.document"), "bonk.example");
  eq(await on(pg, "premium"), false, "premium for no one");
  eq(await on(pg, "premium", OTHER), false, "premium for another account");
  eq(await on(pg, "premium", ME), true, "premium for its account");
  eq(await on(pg, "ads", ME), true, "ads by default");
  eq(await value(pg, "banner"), "off", "a string flag's default");
  eq(await on(pg, "quiet"), false, "a flag with one value everywhere");
  await pg.close();
});

const LIVE = `${SPEC}\nflagsLive: {database: "psql", url: "https://shop.example:8443"}`;
Deno.test("a live database follows flagd's baked document until the first push", async () => {
  const { sql, document } = await exported(LIVE, "flagd");
  const pg = await db(sql, false);
  eq((await pg.query("SELECT host, doc = $1::jsonb AS matches FROM pronto_flags.live", [JSON.stringify(document)])).rows,
    [{ host: "shop.example", matches: true }], "first release, before a push");
  eq(await on(pg, "ads"), true, "released default, not local");
  const live = async () => (await pg.query("SELECT doc, host, at::text FROM pronto_flags.live")).rows;
  const seeded = await live();
  await pg.exec(sql);
  eq(await live(), seeded, "identical replay preserves the seed timestamp");
  await pg.exec(await exported(LIVE.replace("quiet: {default: false}", "quiet: {default: true}").replace("shop.example", "new.example"), "flagd.sql"));
  eq(await on(pg, "quiet"), true, "a second release before any push changes the default");
  eq((await pg.query("SELECT host FROM pronto_flags.live")).rows, [{ host: "new.example" }], "the seed host follows too");
  await put(pg, { flags: {} }, "pushed.example");
  const pushed = await live();
  await pg.exec(sql);
  eq(await live(), pushed, "replay leaves the pushed row untouched");
  await pg.close();
});

Deno.test("a row from before the seed marker belongs to the operator", async () => {
  const pg = new PGlite();
  await pg.exec(`CREATE SCHEMA pronto_flags;
    CREATE TABLE pronto_flags.live (one boolean PRIMARY KEY DEFAULT true CHECK (one), doc jsonb NOT NULL, host text NOT NULL, at timestamptz NOT NULL DEFAULT now());
    INSERT INTO pronto_flags.live (doc, host, at) VALUES ('{"flags":{}}', 'old.example', '2000-01-01 UTC')`);
  await pg.exec(await exported(LIVE, "flagd.sql"));
  eq((await pg.query("SELECT doc, host, at = '2000-01-01 UTC' AS preserved, seeded FROM pronto_flags.live")).rows,
    [{ doc: { flags: {} }, host: "old.example", preserved: true, seeded: false }], "upgrade preserves the existing row");
  await pg.close();
});

Deno.test("at hand: a test database holds the baked flags at hand's host even with a live database configured", async () => {
  const sql = await exported(`${SPEC}\nflagsLive: database: "psql"`, "flagd.sql");
  const pg = await db(sql, true);
  eq(await on(pg, "premium"), true, "premium's local value");
  eq(await on(pg, "ads"), false, "ads' local value");
  eq(await value(pg, "banner"), "on", "a string flag's local value");
  await put(pg, { flags: {} }, "pushed.example");
  await pg.exec(sql);
  eq(await on(pg, "premium"), true, "after a replay");
  await pg.close();
  const rel = await db(sql, false);
  eq((await rel.query("SELECT host FROM pronto_flags.live")).rows, [{ host: "" }], "no site: empty host as on push");
  await rel.close();
});

Deno.test("a push's canary: on for the testers alone, then the final document for everyone", async () => {
  const pg = await db(await exported(SPEC, "flagd.sql"), false);
  const doc = await exported(SPEC, "flagd.document");
  // As live.nu's canary-doc wrote it before PRONTO-284 (an older version may still hold one): old and new variants, the testers' test first, then the rule it had.
  const canary = structuredClone(doc);
  canary.flags.premium = {
    state: "ENABLED", variants: { ...doc.flags.premium.variants, old: false, new: true }, defaultVariant: "default",
    targeting: { if: [{ in: [{ var: "targetingKey" }, [TESTER]] }, "new", doc.flags.premium.targeting] },
  };
  canary.flags.fresh = { state: "ENABLED", variants: { old: false, new: true }, defaultVariant: "old", targeting: { if: [{ in: [{ var: "targetingKey" }, [TESTER]] }, "new", "old"] } };
  await put(pg, canary, "bonk.example");
  eq(await on(pg, "premium", TESTER), true, "the tester reads the new value");
  eq(await on(pg, "premium", OTHER), false, "another account the old one");
  eq(await on(pg, "premium", ME), true, "the flag's account its local value, as before");
  eq(await on(pg, "fresh", TESTER), true, "a new flag for the tester");
  eq(await on(pg, "fresh", OTHER), false, "a new flag off for everyone else");
  await put(pg, await exported(SPEC.replace("premium: {default: false", "premium: {default: true"), "flagd.document"), "bonk.example");
  eq(await on(pg, "premium", OTHER), true, "the final document: on for everyone");
  await pg.close();
});

Deno.test("a targeting the evaluator cannot evaluate raises, never the default; null or an unknown variant reads the default; a disabled flag reads nothing", async () => {
  const pg = await db(await exported(SPEC, "flagd.sql"), false);
  await put(pg, {
    flags: {
      odd: { state: "ENABLED", variants: { on: true, off: false }, defaultVariant: "off", targeting: { if: [{ "==": [1, 1] }, "on", "off"] } },
      gone: { state: "DISABLED", variants: { on: true }, defaultVariant: "on" },
      stray: { state: "ENABLED", variants: { on: true, off: false }, defaultVariant: "on", targeting: { if: [true, "missing", "off"] } },
      nil: { state: "ENABLED", variants: { on: true, off: false }, defaultVariant: "on", targeting: { if: [false, "off"] } },
    },
  }, "localhost");
  const refusal = async (sql: string) => { try { await pg.query(sql); } catch (e) { return (e as Error).message; } return "answered"; };
  const lacks = "pronto_flags: no operator == in this evaluator";
  eq(await refusal("SELECT pronto_flags.flag_on('odd')"), lacks, "flag_on raises on an operator it lacks");
  eq(await refusal("SELECT pronto_flags.flag_value('odd')"), lacks, "flag_value raises on it");
  eq(await refusal("SELECT pronto_flags.flag_on_strict('odd')"), lacks, "the gate's name raises on it");
  eq((await pg.query<{ v: boolean }>("SELECT pronto_flags.flag_on_strict('gone') AS v, pronto_flags.flag_on_strict('missing') AS w")).rows[0], { v: false, w: false } as never, "a disabled or missing flag is off");
  eq(await on(pg, "gone"), false, "a disabled flag");
  eq(await on(pg, "stray"), true, "a variant the document lacks: the default variant");
  eq(await on(pg, "nil"), true, "a targeting that yields null: the default variant");
  await pg.close();
});

Deno.test("only the database's owner writes the flags", async () => {
  const pg = await db(await exported(SPEC, "flagd.sql"), false);
  await pg.exec("CREATE ROLE app_user; GRANT USAGE ON SCHEMA public TO app_user; SET ROLE app_user;");
  eq(await on(pg, "ads"), false, "an app role reads a flag");
  for (const write of ["SELECT pronto_flags.put('{}'::jsonb, 'localhost')", "SELECT pronto_flags.fill_local()", "INSERT INTO pronto_flags.at_hand DEFAULT VALUES", "SELECT * FROM pronto_flags.live"]) {
    const err = await pg.exec(write).then(() => null, (e) => e);
    eq(err !== null, true, `${write} refused for an app role`);
  }
  await pg.close();
});

Deno.test("a value holding a quote or a backslash reads back as written", async () => {
  const pg = await db(await exported(`flags: x: {default: "off", local: "it's \\\\ on"}`, "flagd.sql"), true);
  eq(await value(pg, "x"), "it's \\ on", "the local value");
  await pg.close();
});

// What real flagd v0.18 answered for these rules and keys (OFREP, one run per key), pinned: the database must bucket a
// player as the page does. A flagd upgrade that moves them (v0.15 and v0.18 both did) fails here before it splits a cohort.
Deno.test("fractional buckets as flagd v0.18 does: murmur3 of the CBOR of [flagKey, targetingKey], (hash * weights) >> 32", async () => {
  const pg = await db(await exported(SPEC, "flagd.sql"), false);
  const variants = { a: "a", b: "b", c: "c" };
  const flag = (fractional: unknown) => ({ state: "ENABLED", variants, defaultVariant: "a", targeting: { fractional } });
  await put(pg, {
    flags: {
      three: flag([["a", 20], ["b", 30], ["c", 50]]),
      own: flag([{ var: "targetingKey" }, ["a", 50], ["b", 50]]),
      bare: flag([["a"], ["b"], ["c"]]),
      long: flag([["a", 1], ["b", 1]]),
      none: flag([["b", 0], ["c", 0]]),
      later: { state: "ENABLED", variants, defaultVariant: "a", targeting: { if: [{ in: [{ var: "host" }, ["elsewhere"]] }, "c", { fractional: [["b", 100], ["c", 0]] }] } },
    },
  }, "bonk.example");
  const nums = [...Array(25)].map((_, i) => `${i + 1}`);
  const keys30 = [...nums, ME, TESTER, OTHER, "5f8d3c2e-1111-4222-8333-444455556666", "é☃"];
  const keys21 = [...nums.slice(0, 20), "k".repeat(40)];
  // The page's keys are player uuids and flag_value takes a uuid, so the table of other strings goes through the rule itself.
  const raw = async (flag: string, keys: string[]) => {
    const out: string[] = [];
    for (const k of keys) {
      const r = await pg.query<{ v: unknown }>(
        "SELECT pronto_flags.rule((SELECT doc -> 'flags' -> $1::text -> 'targeting' FROM pronto_flags.live), jsonb_build_object('host', 'x', 'targetingKey', $2::text, '$flagd', jsonb_build_object('flagKey', $1::text))) AS v",
        [flag, k],
      );
      out.push(String(r.rows[0].v));
    }
    return out.join("");
  };
  eq(await raw("three", keys30), "bccaccccabcaccbbaaccccccbbaccb", "20/30/50 across 30 keys");
  eq(await raw("own", keys21), "abaaabbbbbaaaaababbaa", "a bucketing value of its own is hashed alone");
  eq(await raw("bare", keys21), "babbcaaccccacabbbbbac", "weights left out are 1 each; a 40-byte key takes CBOR's one-byte length");
  eq(await raw("long", keys21), "abaaabaaabbabbabaabaa", "a flag key of another length");
  eq(await [ME, TESTER, OTHER].reduce(async (s, p) => (await s) + await value(pg, "three", p), Promise.resolve("")), "bac", "flag_value through a player uuid: the same buckets");
  eq(await value(pg, "three"), "a", "no targetingKey reads the default variant, as flagd's TARGETING_KEY_MISSING does");
  eq(await value(pg, "none"), "a", "weights summing to 0 read the default variant");
  eq(await value(pg, "later", ME), "b", "a fractional as a branch of an if");
  eq(await value(pg, "own"), "a", "a null bucketing value reads the default variant");
  await pg.close();
});

Deno.test("a fractional rule that is malformed raises", async () => {
  const pg = await db(await exported(SPEC, "flagd.sql"), false);
  const bad = (fractional: unknown) => ({ state: "ENABLED", variants: { a: 1 }, defaultVariant: "a", targeting: { fractional } });
  await put(pg, { flags: { empty: bad([]), notlist: bad([["a", 1], "b"]), wide: bad([["a", 2147483647], ["a", 1]]), num: bad([{ var: "x" }, ["a", 1]]), text: bad([["a", "5"]]), half: bad([["a", 1.5]]), huge: bad([["a", 1e30]]) } }, "localhost");
  const refusal = async (f: string) => { try { await pg.query("SELECT pronto_flags.flag_on($1, $2::uuid)", [f, ME]); } catch (e) { return (e as Error).message; } return "answered"; };
  eq(await refusal("empty"), "pronto_flags: a fractional rule needs a distribution: []", "no distribution");
  eq(await refusal("notlist"), 'pronto_flags: a fractional distribution is [variant, weight]: "b"', "an element that is no pair");
  eq(await refusal("wide"), "pronto_flags: the weights of a fractional rule sum past 2147483647", "weights past the limit");
  const whole = "pronto_flags: a fractional weight is a whole number up to 2147483647: ";
  eq(await refusal("text"), `${whole}"5"`, "a weight that is a string");
  eq(await refusal("half"), `${whole}1.5`, "a weight that is not whole");
  eq(await refusal("huge"), `${whole}1000000000000000000000000000000`, "a weight past the limit");
  eq(await refusal("num"), "answered", "a bucketing value the context lacks reads the default variant");
  await pg.close();
});

// ---------------------------------------------------------------------------------------------------------------------
// The shim (flagsUpstream): the same readers over either store, a switch between them, and the comparison that guards it.
//
// What is real and what is a stand-in. Upstream's evaluator (pronto_flags.evaluate) is PL/V8 over flagd-core, which PGlite
// cannot load, so in every run it is a stand-in here: it answers as mecha's evaluate.js does (the default variant's value for no
// subject; with one, the variant the targeting names, else the default variant) for the one rule shape the generator writes,
// `if in targetingKey`, and raises on any other. Everything else upstream-shaped is, by default, a stand-in too: a table and
// functions of upstream's names and columns written for this test (STANDIN). With UPSTREAM_STORE_SQL naming upstream's own
// flags/store.sql (v1.34.1), the same tests run again on that file, loaded as it is over stubs of mecha's rls_exempt table,
// rls_protect procedure and the anon and app_user roles; only evaluate stays the stand-in.
// ---------------------------------------------------------------------------------------------------------------------

const OPTED = `${SPEC}\nflagsUpstream: true\n`;
// deno-lint-ignore no-explicit-any
const cache = new Map<string, any>();
const cued = async (spec: string, expr: string) => {
  const k = `${expr}\n${spec}`;
  if (!cache.has(k)) cache.set(k, await exported(spec, expr));
  return cache.get(k);
};





const realStore = Deno.env.get("UPSTREAM_STORE_SQL");
const FLAVORS = [{ name: "stand-in", real: false }, ...(realStore ? [{ name: "upstream store.sql", real: true }] : [])];
const upstreamSql = async (real: boolean) => real
  ? `${ROLES}\n${MECHA_STUBS}\n${await Deno.readTextFile(realStore!)}\n${EVALUATE}`
  : `${ROLES}\n${STANDIN}\n${EVALUATE}`;

// A database as a release leaves it: ours (opted in, or not), upstream's objects when asked, the live store's document.
async function shimDb(flavor: { real: boolean } | null, sql: string, seeded = true) {
  const pg = new PGlite();
  await pg.exec(ROLES);
  await pg.exec(sql);
  await put(pg, await cued(SPEC, "flagd.document"), "bonk.example");
  if (flavor) await upstreamSeed(pg, flavor, seeded);
  // A database as a push has left it: seed only seeds, so the flags the live document names are pinned here, as a push pins them.
  if (flavor && seeded) await pin(pg);
  return pg;
}
async function upstreamSeed(pg: PGlite, flavor: { real: boolean }, seeded = true) {
  await pg.exec(await upstreamSql(flavor.real));
  if (!seeded) return;
  const doc = await cued(OPTED, "flagd.upstream.document");
  const defaults = Object.fromEntries(Object.entries(doc.flags as Record<string, { defaultVariant: string }>).map(([k, f]) => [k, f.defaultVariant]));
  await pg.query("SELECT pronto_flags.seed('r1', $1::jsonb, $2::jsonb)", [JSON.stringify(doc), JSON.stringify(defaults)]);
}
// As a push leaves it: every flag the live document names pinned (the switch refuses an unpinned one). Where ours is there.
const pin = (pg: PGlite) => pg.exec(`DO $x$ BEGIN
  IF to_regprocedure('pronto_flags.sync_upstream(jsonb,text,boolean,boolean,jsonb)') IS NOT NULL THEN
    PERFORM pronto_flags.sync_upstream(l.doc, l.host, false, false, '{}'::jsonb) FROM pronto_flags.live l;
  END IF;
END $x$`);
const use = (pg: PGlite, store: string, subjects: string[] = []) => pg.query<{ v: string }>("SELECT pronto_flags.use_store($1, $2::uuid[]) AS v", [store, `{${subjects.join(",")}}`]);
const diffs = async (pg: PGlite, subjects: string[] = []) =>
  (await pg.query<{ flag: string; subject: string | null; difference: string }>("SELECT flag, subject, difference FROM pronto_flags.compare_stores($1::uuid[]) ORDER BY flag, subject NULLS FIRST", [`{${subjects.join(",")}}`])).rows;
const chosen = async (pg: PGlite) => (await pg.query<{ store: string }>("SELECT store FROM pronto_flags_switch.chosen")).rows[0].store;
const refused = async (pg: PGlite, sql: string, params: unknown[] = []) => { try { await pg.query(sql, params); } catch (e) { return (e as Error).message; } return "answered"; };
const readings = async (pg: PGlite) => ({
  premium: [await on(pg, "premium"), await on(pg, "premium", OTHER), await on(pg, "premium", ME)],
  ads: [await on(pg, "ads"), await on(pg, "ads", ME)],
  banner: [await value(pg, "banner"), await value(pg, "banner", ME)],
  quiet: await on(pg, "quiet"),
  unknown: [await on(pg, "nope"), await value(pg, "nope", ME)],
  strict: [(await pg.query<{ v: boolean }>("SELECT pronto_flags.flag_on_strict('premium', $1::uuid) AS v", [ME])).rows[0].v, (await pg.query<{ v: boolean }>("SELECT pronto_flags.flag_on_strict('nope') AS v")).rows[0].v],
});
const AS_READ = { premium: [false, false, true], ads: [true, true], banner: ["off", "off"], quiet: false, unknown: [false, null], strict: [true, false] };

Deno.test("an app that did not opt in generates what it did: no shim, and the same document", async () => {
  const plain = await cued(SPEC, "flagd.sql") as string;
  for (const name of ["pronto_flags_switch", "flag_read_live", "flag_read_upstream", "compare_stores", "use_store"]) eq(plain.includes(name), false, `${name} not in the plain SQL`);
  eq(plain.includes("CREATE OR REPLACE FUNCTION pronto_flags.flag_read(flag text, player uuid)"), true, "flag_read is defined as before");
  eq(await cued(OPTED, "flagd.document"), await cued(SPEC, "flagd.document"), "opting in leaves flagd's document alone");
  const sql = await cued(OPTED, "flagd.sql") as string;
  eq(sql.includes("CREATE OR REPLACE FUNCTION pronto_flags.flag_read_live(flag text, player uuid)"), true, "opted in: the live reader keeps the old body under another name");
  eq((sql.match(/CREATE OR REPLACE FUNCTION pronto_flags\.flag_(value|on|on_strict)\(/g) ?? []).length, 3, "the public readers are defined once each");
  // Opting in adds the shim and renames the live reader: take those out and what is left is the plain SQL, byte for byte.
  const stripped = sql
    .replace(/\n-- Which store the readers read[\s\S]*?flag_read_upstream\(text, uuid\) FROM PUBLIC;\n/, "\n")
    .replace(/\n-- Every flag in both stores[\s\S]*$/, "")
    .replace("pronto_flags.flag_read_live(flag text, player uuid)", "pronto_flags.flag_read(flag text, player uuid)");
  eq(stripped.length > 1000 && stripped === plain, true, "opted in, less the shim, is what an app that did not opt in gets");
  eq(await cued(SPEC, "flagd.upstream"), null, "and its flagd.upstream is null");
});

Deno.test("the generated flags.flagd.json: variants, accounts as a rule with no else, the dev tier's defaults, a refusal for a client flag with accounts", async () => {
  const up = await cued(OPTED, "flagd.upstream");
  eq(up.document.flags.ads, { state: "ENABLED", variants: { on: true, off: false }, defaultVariant: "on" }, "a boolean flag: on and off");
  eq(up.document.flags.banner.variants, { default: "off", local: "on" }, "a string flag: default and local");
  eq(up.document.flags.premium.targeting, { if: [{ in: [{ var: "targetingKey" }, [ME]] }, "on"] }, "accounts: a rule that falls through to the default variant");
  eq(up.tier, { premium: "on", ads: "off", banner: "local" }, "local values are the dev tier's defaults, where they differ");
  eq(await cued(OPTED, "code.meta.tiers.dev.flags"), {}, "the dev layer sits in the app's code, where upstream's #App reads it, and names no flag upstream's list lacks");
  eq(await cued(`${OPTED}code: flagDefinitions: flags: {premium: _, ads: _}\n`, "code.meta.tiers.dev.flags"), { premium: "on", ads: "off" }, "but those it holds");
  eq(up.refused, [], "nothing refused");
  const client = await cued(`${OPTED}flags: arena: {default: false, local: true, accounts: ["${ME}"], client: true}\n`, "flagd.upstream");
  eq(client.refused, ["arena"], "a client flag with accounts is refused");
  eq("targeting" in client.document.flags.arena, false, "its accounts are never written");
  const same = await cued(`${OPTED}flags: {arena: {default: true, local: true, accounts: ["${ME}"], client: true}, gate: {default: false, local: false, accounts: ["${ME}"]}}\n`, "flagd.upstream");
  eq(same.refused, [], "accounts where local is the default say nothing: not refused");
  eq("targeting" in same.document.flags.gate, false, "and write no rule");
  eq("arena" in same.tier || "gate" in same.tier, false, "nor a dev default");
});

for (const flavor of FLAVORS) {
  const label = (s: string) => `${s} [upstream: ${flavor.name}]`;

  Deno.test(label("both stores answer every reader alike: on, off, targeted, unknown, an explicit player"), async () => {
    const sql = await cued(OPTED, "flagd.sql") as string;
    const live = await shimDb(null, sql);
    eq(await readings(live), AS_READ, "switch on live");
    eq(await chosen(live), "live", "the switch starts at live");
    const plainSql = await cued(SPEC, "flagd.sql") as string;
    const old = await shimDb(null, plainSql);
    eq(await readings(old), AS_READ, "the readers as an app without the shim has them");
    await old.close();
    await upstreamSeed(live, flavor);
    await pin(live);
    eq(await diffs(live, [ME, OTHER, TESTER]), [], "no differences for these subjects");
    eq((await use(live, "upstream", [ME, OTHER, TESTER])).rows[0].v, "upstream", "switched");
    eq(await readings(live), AS_READ, "switch on upstream");
    await live.close();
  });

  Deno.test(label("the untargeted path never asks upstream's evaluator; a targeted one with a player does"), async () => {
    const pg = await shimDb(flavor, await cued(OPTED, "flagd.sql") as string);
    await use(pg, "upstream");
    await pg.exec("SET pronto_flags.evaluate_forbidden = 'on'");
    eq(await on(pg, "ads", ME), true, "an untargeted flag, a player");
    eq(await on(pg, "quiet"), false, "an untargeted flag, none");
    eq(await on(pg, "premium"), false, "a targeted flag with no player reads its default variant");
    const err = await refused(pg, "SELECT pronto_flags.flag_on('premium', $1::uuid)", [ME]);
    eq(err, `the evaluator was asked about premium`, "a targeted flag with a player asks it");
    await pg.close();
  });

  Deno.test(label("an explicit player is honoured whoever the caller is, session or none"), async () => {
    const pg = await shimDb(flavor, await cued(OPTED, "flagd.sql") as string);
    await use(pg, "upstream");
    eq(await on(pg, "premium", ME), true, "no session at all");
    await pg.exec(`SELECT set_config('request.jwt.claims', '{"sub":"${OTHER}"}', false)`);
    eq(await on(pg, "premium", ME), true, "a session of someone else: the player argument wins");
    eq(await on(pg, "premium"), false, "no player argument: no one, never the session's sub");
    await pg.close();
  });

  Deno.test(label("the comparison finds a value mismatch, per subject, and a flag only one store has; the switch refuses them, and back to live always works"), async () => {
    const pg = await shimDb(flavor, await cued(OPTED, "flagd.sql") as string);
    eq(await diffs(pg, [ME, OTHER]), [], "equal stores: nothing");
    await pg.exec("UPDATE pronto_flags.definitions SET override_variant = 'on' WHERE key = 'quiet'");
    eq(await diffs(pg), [
      { flag: "quiet", subject: null, difference: "value differs" },
      { flag: "quiet", subject: ME, difference: "value differs" },
    ], "an override on one side: for no subject, and for the account the rules name");
    const err = await refused(pg, "SELECT pronto_flags.use_store('upstream')");
    eq(err.startsWith("pronto_flags: 2 differences between the stores, the switch stays: quiet: value differs"), true, `refused, saying which: ${err}`);
    eq(await chosen(pg), "live", "the switch stayed");
    eq(await on(pg, "quiet"), false, "and the readers read live");
    await pg.exec("UPDATE pronto_flags.definitions SET override_variant = 'off' WHERE key = 'quiet'");
    // A subject-only difference: upstream's rule names OTHER too. No subject is given, and the comparison finds it.
    await pg.query("UPDATE pronto_flags.definitions SET definition = jsonb_set(definition, '{targeting,if,0,in,1}', $1::jsonb) WHERE key = 'premium'", [JSON.stringify([ME, OTHER])]);
    eq(await diffs(pg), [{ flag: "premium", subject: OTHER, difference: "value differs" }], "the account upstream's rule names, compared though not asked for");
    eq((await refused(pg, "SELECT pronto_flags.use_store('upstream')")).includes("premium for " + OTHER), true, "and refused with no subjects given");
    await pg.query("UPDATE pronto_flags.definitions SET definition = jsonb_set(definition, '{targeting,if,0,in,1}', $1::jsonb) WHERE key = 'premium'", [JSON.stringify([ME])]);
    eq((await use(pg, "upstream")).rows[0].v, "upstream", "reconciled: allowed");
    await pg.exec("UPDATE pronto_flags.definitions SET override_variant = 'on' WHERE key = 'quiet'");
    eq(await on(pg, "quiet"), true, "readers now read upstream, an override included");
    eq((await use(pg, "live", [OTHER])).rows[0].v, "live", "back to live, with differences standing");
    eq(await on(pg, "quiet"), false, "readers read live again");
    await pg.exec("UPDATE pronto_flags.definitions SET override_variant = 'off' WHERE key = 'quiet'");
    // One-sided flags, either way.
    await pg.exec(`SELECT pronto_flags.seed('r2', (SELECT jsonb_build_object('flags', jsonb_object_agg(key, definition) || '{"only_up":{"state":"ENABLED","variants":{"on":true,"off":false},"defaultVariant":"on"}}'::jsonb) FROM pronto_flags.definitions), (SELECT jsonb_object_agg(key, deployment_default) || '{"only_up":"on"}'::jsonb FROM pronto_flags.definitions))`);
    await put(pg, { flags: { ...(await cued(SPEC, "flagd.document")).flags, only_live: { state: "ENABLED", variants: { on: true }, defaultVariant: "on" } } }, "bonk.example");
    eq(await diffs(pg, [ME]), [
      { flag: "only_live", subject: null, difference: "only in live" },
      { flag: "only_up", subject: null, difference: "only in upstream" },
    ], "one-sided flags");
    eq((await refused(pg, "SELECT pronto_flags.use_store('upstream')")).startsWith("pronto_flags: 2 differences"), true, "refused");
    eq(await refused(pg, "SELECT pronto_flags.use_store('elsewhere')"), "pronto_flags: a store is live or upstream, not elsewhere", "no third store");
    await pg.close();
  });

  Deno.test(label("a store that raises is a difference, never a quiet default"), async () => {
    const pg = await shimDb(flavor, await cued(OPTED, "flagd.sql") as string);
    await put(pg, { flags: { ...(await cued(SPEC, "flagd.document")).flags, quiet: { state: "ENABLED", variants: { on: true, off: false }, defaultVariant: "off", targeting: { if: [{ "==": [1, 1] }, "on", "off"] } } } }, "bonk.example");
    eq(await diffs(pg), [
      { flag: "quiet", subject: null, difference: "live raises" },
      { flag: "quiet", subject: ME, difference: "live raises" },
    ], "live's rule it cannot evaluate");
    await pg.close();
  });

  Deno.test(label("an account only one store's rules name is compared without being asked"), async () => {
    const LIVEONLY = "0b0b0b0b-0000-4000-8000-0000000000a1", UPONLY = "0b0b0b0b-0000-4000-8000-0000000000a2";
    const pg = await shimDb(flavor, await cued(OPTED, "flagd.sql") as string);
    const live = (accounts: string[]) => ({ flags: { premium: { state: "ENABLED", variants: { default: false, local: true }, defaultVariant: "default", targeting: { if: [{ in: [{ var: "targetingKey" }, accounts] }, "local", "default"] } } } });
    await put(pg, live([ME, LIVEONLY]), "bonk.example");
    eq(await diffs(pg), [
      { flag: "ads", subject: null, difference: "only in upstream" },
      { flag: "banner", subject: null, difference: "only in upstream" },
      { flag: "premium", subject: LIVEONLY, difference: "value differs" },
      { flag: "quiet", subject: null, difference: "only in upstream" },
    ], "an account only live's rule names");
    await put(pg, live([ME]), "bonk.example");
    await pg.query("UPDATE pronto_flags.definitions SET definition = jsonb_set(definition, '{targeting,if,0,in,1}', $1::jsonb) WHERE key = 'premium'", [JSON.stringify([ME, UPONLY])]);
    eq((await diffs(pg)).filter((d) => d.flag === "premium"), [{ flag: "premium", subject: UPONLY, difference: "value differs" }], "an account only upstream's rule names");
    await pg.close();
  });

  Deno.test(label("an operator's value override on a variant is read through both of upstream's paths, and compared"), async () => {
    const pg = await shimDb(flavor, await cued(OPTED, "flagd.sql") as string);
    await pg.exec(`UPDATE pronto_flags.definitions SET value_overrides = '{"on": false}' WHERE key IN ('ads', 'premium')`);
    eq(await diffs(pg), [
      { flag: "ads", subject: null, difference: "value differs" },
      { flag: "ads", subject: ME, difference: "value differs" },
      { flag: "premium", subject: ME, difference: "value differs" },
    ], "the override differs from live's value: untargeted, and targeted for the account");
    eq((await refused(pg, "SELECT pronto_flags.use_store('upstream')")).startsWith("pronto_flags: 3 differences"), true, "so the switch is refused");
    await pg.exec("UPDATE pronto_flags_switch.chosen SET store = 'upstream'");
    eq([await on(pg, "ads"), await on(pg, "ads", ME), await on(pg, "premium", ME)], [false, false, false], "read upstream (the owner's own write of the row), the overridden value on both paths");
    await pg.close();
  });

  Deno.test(label("the switch to upstream locks both stores until it ends and compares once; live takes no lock; a snapshot older than the lock is refused"), async () => {
    const pg = await shimDb(flavor, await cued(OPTED, "flagd.sql") as string);
    const locks = async () => (await pg.query<{ n: number }>("SELECT count(*)::int AS n FROM pg_locks l JOIN pg_class c ON c.oid = l.relation JOIN pg_namespace s ON s.oid = c.relnamespace WHERE s.nspname = 'pronto_flags' AND c.relname IN ('live', 'definitions') AND l.mode = 'ShareLock' AND l.granted")).rows[0].n;
    await pg.exec("BEGIN");
    await use(pg, "live");
    eq(await locks(), 0, "live: no lock");
    await pg.exec("ROLLBACK");
    await pg.exec("BEGIN");
    await use(pg, "upstream");
    eq(await locks(), 2, "upstream: both stores locked against writes, until the transaction ends");
    await pg.exec("ROLLBACK");
    eq(await locks(), 0, "and released with it");
    await pg.exec("BEGIN ISOLATION LEVEL REPEATABLE READ");
    const err = await refused(pg, "SELECT pronto_flags.use_store('upstream')");
    await pg.exec("ROLLBACK");
    eq(err, "pronto_flags: the switch compares in a read committed transaction, not repeatable read", "a snapshot taken before the lock is refused");
    eq(await chosen(pg), "live", "nothing moved");
    await pg.close();
  });

  Deno.test(label("the switch refuses no subjects while either store has a fractional rule; its lock waits 5 s at most"), async () => {
    const sql = await cued(OPTED, "flagd.sql") as string;
    const fractional = { state: "ENABLED", variants: { a: "a", b: "b" }, defaultVariant: "a", targeting: { fractional: [["a", 50], ["b", 50]] } };
    const message = "pronto_flags: a store has a fractional rule, which buckets by subject: give sampled players in subjects";
    const live = await shimDb(flavor, sql);
    eq((await live.query<{ c: string[] }>("SELECT proconfig AS c FROM pg_proc WHERE proname = 'use_store'")).rows[0].c.includes("lock_timeout=5s"), true, "use_store waits 5 s for its lock");
    await put(live, { flags: { ...(await cued(SPEC, "flagd.document")).flags, spread: fractional } }, "bonk.example");
    eq(await refused(live, "SELECT pronto_flags.use_store('upstream')"), message, "a fractional rule in live, no subjects");
    eq(await refused(live, "SELECT pronto_flags.use_store('upstream', '{}')"), message, "an empty list of subjects too");
    eq(await refused(live, "SELECT pronto_flags.use_store('upstream', '{NULL}')"), message, "a list of only NULL subjects too: it names no one");
    eq((await refused(live, "SELECT pronto_flags.use_store('upstream', $1::uuid[])", [`{${ME}}`])).startsWith("pronto_flags: "), true, "with subjects it goes on to compare");
    eq((await refused(live, "SELECT pronto_flags.use_store('upstream', $1::uuid[])", [`{${ME}}`])) !== message, true, "and is not the fractional refusal");
    eq((await use(live, "live")).rows[0].v, "live", "live is never refused");
    await live.close();
    const up = await shimDb(flavor, sql);
    await up.query("SELECT pronto_flags.seed('r2', (SELECT jsonb_build_object('flags', jsonb_object_agg(key, definition) || $1::jsonb) FROM pronto_flags.definitions), (SELECT jsonb_object_agg(key, deployment_default) || '{\"spread\":\"a\"}'::jsonb FROM pronto_flags.definitions))", [JSON.stringify({ spread: fractional })]);
    eq(await refused(up, "SELECT pronto_flags.use_store('upstream')"), message, "a fractional rule in upstream's definitions, no subjects");
    await up.close();
  });

  Deno.test(label("a rollback to the previous release's SQL and the shim again: the readers read live meanwhile, and the switch is kept"), async () => {
    const sql = await cued(OPTED, "flagd.sql") as string;
    const pg = await shimDb(flavor, sql);
    await use(pg, "upstream");
    await pg.exec(await cued(SPEC, "flagd.sql") as string);
    eq(await readings(pg), AS_READ, "the previous release's readers, over the same database");
    eq(await chosen(pg), "upstream", "the switch is where it was");
    await pg.exec(sql);
    await pg.exec("UPDATE pronto_flags.definitions SET override_variant = 'on' WHERE key = 'quiet'");
    eq(await on(pg, "quiet"), true, "the shim again reads upstream");
    await pg.close();
  });

  Deno.test(label("a replay in either order leaves the switch where it was, and the readers working"), async () => {
    const sql = await cued(OPTED, "flagd.sql") as string;
    // Ours, then upstream's objects (a release's order), then ours again (the next release's replay).
    const a = await shimDb(flavor, sql);
    await use(a, "upstream");
    await a.exec(sql);
    eq(await chosen(a), "upstream", "ours replayed after upstream's: still upstream");
    eq(await readings(a), AS_READ, "readers after the replay");
    await a.close();
    // Upstream's objects first, then ours.
    const b = new PGlite();
    await b.exec(ROLES);
    await upstreamSeed(b, flavor);
    await b.exec(sql);
    await put(b, await cued(SPEC, "flagd.document"), "bonk.example");
    eq(await chosen(b), "live", "ours after upstream's: the switch starts at live");
    eq(await readings(b), AS_READ, "readers over upstream's objects already there");
    await pin(b);
    await use(b, "upstream");
    await b.exec(sql);
    await b.exec(sql);
    eq(await chosen(b), "upstream", "two replays more");
    eq(await readings(b), AS_READ, "readers after them");
    await b.close();
  });

  Deno.test(label("the switch says upstream and upstream's objects are missing: the live store answers, and the owner is told"), async () => {
    const sql = await cued(OPTED, "flagd.sql") as string;
    const pg = await shimDb(null, sql);
    eq(await refused(pg, "SELECT pronto_flags.use_store('upstream')"), "pronto_flags: upstream's flags (pronto_flags.definitions, pronto_flags.resolved) are not in this database", "refused while they are missing");
    await pg.exec("UPDATE pronto_flags_switch.chosen SET store = 'upstream'");
    eq(await readings(pg), AS_READ, "readers fall back to live, not to off and not to an error");
    eq((await diffs(pg)).map((d) => d.difference).every((d) => d === "upstream store missing"), true, "the comparison says upstream is missing");
    await pg.close();
    // Only half of them: the table without the reader.
    const half = await shimDb(null, sql);
    await half.exec("CREATE SCHEMA IF NOT EXISTS pronto_flags; CREATE TABLE pronto_flags.definitions (key text PRIMARY KEY)");
    await half.exec("UPDATE pronto_flags_switch.chosen SET store = 'upstream'");
    eq(await readings(half), AS_READ, "with only upstream's table, live still answers");
    await half.close();
  });

  Deno.test(label("an ordinary role reads as before and gains nothing: no switch, no comparison, no store, no helper"), async () => {
    const pg = await shimDb(flavor, await cued(OPTED, "flagd.sql") as string);
    await use(pg, "upstream");
    await pg.exec("GRANT USAGE ON SCHEMA public TO app_user; SET ROLE app_user");
    eq(await readings(pg), AS_READ, "app_user reads, as the owner does, upstream's values, targeted by explicit player");
    for (
      const sql of [
        "SELECT pronto_flags.use_store('live')",
        "SELECT pronto_flags.compare_stores()",
        "SELECT pronto_flags.flag_read_live('ads', NULL)",
        "SELECT pronto_flags.flag_read_upstream('ads', NULL)",
        "SELECT pronto_flags.resolved('ads', NULL)",
        "SELECT * FROM pronto_flags_switch.chosen",
        "UPDATE pronto_flags_switch.chosen SET store = 'live'",
        "INSERT INTO pronto_flags_switch.chosen VALUES (true, 'live', now())",
        "SELECT * FROM pronto_flags.definitions",
        "SELECT pronto_flags.put('{}'::jsonb, 'localhost')",
      ]
    ) eq((await refused(pg, sql)) !== "answered", true, `${sql} refused for an app role`);
    await pg.exec("RESET ROLE");
    eq(await chosen(pg), "upstream", "the switch is where the owner left it");
    await pg.close();
  });
}

// A role with TEMP can create a type in its pg_temp schema, which a search_path of pg_catalog alone still searches first for types:
// code naming one (a cast to jsonb) would run the role's check as the function's owner. pg_temp last closes it.
Deno.test("an ordinary role's pg_temp domain shadowing a type never runs as the owner, in the plain SQL or the shim's", async () => {
  for (const [name, sql] of [["plain", await cued(SPEC, "flagd.sql") as string], ["opted in", await cued(OPTED, "flagd.sql") as string]]) {
    const pg = await shimDb(null, sql);
    await pg.exec("GRANT USAGE ON SCHEMA public TO app_user; SET ROLE app_user");
    await pg.exec(`CREATE FUNCTION pg_temp.evil(x pg_catalog.jsonb) RETURNS boolean LANGUAGE plpgsql AS $e$ BEGIN IF current_user <> 'app_user' THEN RAISE EXCEPTION 'shadow ran as %', current_user; END IF; RETURN true; END $e$;
      CREATE DOMAIN pg_temp.jsonb AS pg_catalog.jsonb CHECK (pg_temp.evil(VALUE))`);
    eq(await refused(pg, "SELECT pronto_flags.flag_on('premium', $1::uuid)", [ME]), "answered", `${name}: a reader as an ordinary role with the shadow in place`);
    eq(await refused(pg, "SELECT pronto_flags.flag_value('banner')"), "answered", `${name}: another reader`);
    await pg.close();
  }
});


// ---------------------------------------------------------------------------------------------------------------------
// put_both: the live document and upstream's overrides in one transaction, for an app that opted in.

const HOST = "bonk.example";
const flagdDoc = async () => structuredClone(await cued(SPEC, "flagd.document"));
// The live document with a flag's default set, as live.nu's set-default does, and with a flag turned off in its own way.
// deno-lint-ignore no-explicit-any
const withDefault = async (flag: string, v: unknown, base?: any) => { const d = structuredClone(base ?? await flagdDoc()); d.flags[flag].variants.default = v; return d; };
// live.nu's off-form: default false, no accounts, the host branch kept.
// deno-lint-ignore no-explicit-any
const turnedOff = async (flag: string, base?: any) => {
  const d = structuredClone(base ?? await flagdDoc());
  const f = d.flags[flag];
  f.variants = { default: false, local: f.variants.local };
  f.targeting = { if: [f.targeting.if[0], "local", "default"] };
  return d;
};
const both = (pg: PGlite, doc: unknown, host = HOST) => pg.query("SELECT pronto_flags.put_both($1::jsonb, $2)", [JSON.stringify(doc), host]);
const warned = async (pg: PGlite, doc: unknown) => {
  const n: string[] = [];
  await pg.query("SELECT pronto_flags.put_both($1::jsonb, $2)", [JSON.stringify(doc), HOST], { onNotice: (x: { severity: string; message: string }) => { if (x.severity === "WARNING") n.push(x.message); } } as never);
  return n;
};
// The overrides with their keys sorted: jsonb keeps them by length, not by name.
const row = async (pg: PGlite, key: string) => {
  const r = (await pg.query<{ override_variant: string | null; value_overrides: Record<string, unknown> }>("SELECT override_variant, value_overrides FROM pronto_flags.definitions WHERE key = $1", [key])).rows[0];
  return { override_variant: r.override_variant, value_overrides: Object.fromEntries(Object.entries(r.value_overrides).sort(([a], [b]) => a.localeCompare(b))) };
};
const liveDoc = async (pg: PGlite) => (await pg.query<{ doc: unknown }>("SELECT doc FROM pronto_flags.live")).rows[0].doc;
const failure = (pg: PGlite, doc: unknown) => refused(pg, "SELECT pronto_flags.put_both($1::jsonb, $2)", [JSON.stringify(doc), HOST]);
const NEEDS = "; this needs a release";

for (const flavor of FLAVORS) {
  const label = (s: string) => `${s} [upstream: ${flavor.name}]`;
  const opted = (seeded = true) => cued(OPTED, "flagd.sql").then((sql) => shimDb(flavor, sql as string, seeded));
  // Every reader, with the switch on each store, for the flags and players the document names.
  const same = async (pg: PGlite, what: string) => {
    eq(await diffs(pg, [ME, OTHER]), [], `${what}: no difference between the stores`);
    const was = await chosen(pg);
    const live = await readings(pg);
    await pg.exec("UPDATE pronto_flags_switch.chosen SET store = 'upstream'");
    const up = await readings(pg);
    await pg.exec(`UPDATE pronto_flags_switch.chosen SET store = '${was}'`);
    eq(up, live, `${what}: the readers answer alike on either store`);
    return live;
  };

  Deno.test(label("a baked seed cannot switch stores until put_both pins it, then survives replay"), async () => {
    const sql = await cued(`${LIVE}\nflagsUpstream: true`, "flagd.sql") as string;
    const pg = new PGlite();
    await pg.exec(ROLES);
    await pg.exec(sql);
    await upstreamSeed(pg, flavor);
    eq((await refused(pg, "SELECT pronto_flags.use_store('upstream', '{}')")).includes("not pinned"), true, "the seed is not a push");
    await both(pg, await withDefault("quiet", true));
    await use(pg, "upstream");
    await pg.exec(sql);
    eq((await same(pg, "after replay")).quiet, true, "both stores keep the push");
    await pg.close();
  });

  Deno.test(label("put_both: a flip on and off reaches both stores, whichever the switch says, and a flag is pinned even where it reads its declared default"), async () => {
    const pg = await opted();
    eq(await row(pg, "quiet"), { override_variant: "off", value_overrides: { off: false } }, "pinned at the seed: the declared default, written");
    await both(pg, await withDefault("quiet", true));
    eq(await row(pg, "quiet"), { override_variant: "on", value_overrides: { on: true } }, "on: the variant selected and its value pinned");
    eq((await same(pg, "quiet on")).quiet, true, "quiet reads on");
    await both(pg, await withDefault("ads", false));
    eq(await row(pg, "ads"), { override_variant: "off", value_overrides: { off: false } }, "off: the variant selected");
    eq((await same(pg, "ads off")).ads, [false, false], "ads reads off");
    await use(pg, "upstream", [ME, OTHER]);
    await both(pg, await withDefault("quiet", false, await withDefault("ads", false)));
    eq(await row(pg, "quiet"), { override_variant: "off", value_overrides: { off: false } }, "back to the declared default: still pinned, never cleared");
    eq((await same(pg, "quiet back")).quiet, false, "quiet reads off again, with the switch on upstream");
    await pg.close();
  });

  Deno.test(label("put_both: a targeted flag turned fully off overrides the values too, so the account its rule names reads off"), async () => {
    const pg = await opted();
    await both(pg, await withDefault("premium", true));
    eq(await row(pg, "premium"), { override_variant: "on", value_overrides: { on: true } }, "on for everyone");
    eq((await same(pg, "premium on")).premium, [true, true, true], "everyone");
    await both(pg, await withDefault("premium", false));
    eq(await row(pg, "premium"), { override_variant: "off", value_overrides: { off: false, on: true } }, "off by default, the account's variant pinned on");
    eq((await same(pg, "premium off by default")).premium, [false, false, true], "the account still reads on, in both stores");
    await both(pg, await turnedOff("premium"));
    eq(await row(pg, "premium"), { override_variant: "off", value_overrides: { off: false, on: false } }, "fully off: the variant the rule gives its account is overridden by value");
    eq((await same(pg, "premium fully off")).premium, [false, false, false], "no one reads on, the account included");
    await use(pg, "upstream", [ME, OTHER]);
    await both(pg, await flagdDoc());
    eq(await row(pg, "premium"), { override_variant: "off", value_overrides: { off: false, on: true } }, "the spec again: the account's variant pinned on again");
    eq((await same(pg, "premium as the spec")).premium, [false, false, true], "and the account reads on");
    await pg.close();
  });

  Deno.test(label("put_both: a flag that is not boolean overrides its default variant's value; a value of another kind needs a release"), async () => {
    const pg = await opted();
    eq(await row(pg, "banner"), { override_variant: null, value_overrides: { default: "off" } }, "pinned at the seed");
    await both(pg, await withDefault("banner", "sale"));
    eq(await row(pg, "banner"), { override_variant: null, value_overrides: { default: "sale" } }, "a string flag: its default variant's value");
    eq((await same(pg, "banner sale")).banner, ["sale", "sale"], "both read it");
    await both(pg, await withDefault("banner", "on"));
    eq(await row(pg, "banner"), { override_variant: null, value_overrides: { default: "on" } }, "a value another variant also holds: still the default variant, never a selection");
    await use(pg, "upstream", [ME, OTHER]);
    eq(await failure(pg, await withDefault("banner", 5)), `pronto_flags: banner: a value of another kind than the declared one cannot be set while the app runs${NEEDS}`, "a number for a string flag, the switch on upstream");
    eq((await liveDoc(pg) as { flags: { banner: { variants: { default: unknown } } } }).flags.banner.variants.default, "on", "nothing written");
    await pg.close();
  });

  Deno.test(label("put_both: a release that changes a declared default moves no pinned flag"), async () => {
    const pg = await opted();
    await both(pg, await withDefault("ads", false));
    const doc = structuredClone(await cued(OPTED, "flagd.upstream.document"));
    doc.flags.quiet.defaultVariant = "on";
    doc.flags.ads.defaultVariant = "on";
    const defaults = Object.fromEntries(Object.entries(doc.flags as Record<string, { defaultVariant: string }>).map(([k, f]) => [k, f.defaultVariant]));
    await pg.query("SELECT pronto_flags.seed('r2', $1::jsonb, $2::jsonb)", [JSON.stringify(doc), JSON.stringify(defaults)]);
    eq([await row(pg, "quiet"), await row(pg, "ads")], [{ override_variant: "off", value_overrides: { off: false } }, { override_variant: "off", value_overrides: { off: false } }], "the release left the pins");
    eq((await same(pg, "after the reseed")).quiet, false, "quiet still reads off in both stores");
    eq(await diffs(pg, [ME]), [], "no difference");
    // A flag live names that was never pinned moves with the release: the switch refuses it.
    await pg.exec("UPDATE pronto_flags.definitions SET override_variant = NULL, value_overrides = '{}' WHERE key = 'banner'");
    eq(await refused(pg, "SELECT pronto_flags.use_store('upstream', $1::uuid[])", [`{${ME}}`]), "pronto_flags: banner: not pinned in upstream's store: push the flags (pronto-flags push) before switching", "an unpinned flag refuses the switch");
    eq(await chosen(pg), "live", "nothing moved");
    await both(pg, await flagdDoc());
    eq((await use(pg, "upstream", [ME, OTHER])).rows[0].v, "upstream", "a push pins it, and the switch goes");
    await pg.close();
  });

  Deno.test(label("put_both: where the switch says upstream only what this write changes can block it"), async () => {
    const pg = await opted();
    const base = await flagdDoc();
    // A flag only live has, on, and a difference in another flag, both there before the push.
    const drift = structuredClone(base);
    drift.flags.lone = { state: "ENABLED", variants: { on: true, off: false }, defaultVariant: "on" };
    await put(pg, drift, HOST);
    await pg.exec("UPDATE pronto_flags_switch.chosen SET store = 'upstream'");
    const w = await warned(pg, await withDefault("ads", false, drift));
    eq(w, ["pronto_flags: the stores differ: lone: only in live"], "an emergency off beside a difference that was there: said, never refused");
    eq((await row(pg, "ads")).override_variant, "off", "and written");
    // A retired flag: upstream has it, the document does not name it. Left alone, said.
    const retired = structuredClone(await withDefault("ads", true, drift));
    delete retired.flags.quiet;
    const before = await row(pg, "quiet");
    const w2 = await warned(pg, retired);
    eq(w2.some((m) => m.includes("quiet: only in upstream")), true, `a flag the document does not name: said: ${w2}`);
    eq(await row(pg, "quiet"), before, "and left alone upstream");
    // A flag only live has: off may be pushed, on may not, and its accounts count.
    const off = structuredClone(base);
    off.flags.lone = { state: "ENABLED", variants: { on: true, off: false }, defaultVariant: "off" };
    await both(pg, off);
    const lone = structuredClone(off);
    lone.flags.lone.defaultVariant = "on";
    eq(await failure(pg, lone), "pronto_flags: lone: only the live store has this flag, and it cannot be pushed on until a release adds it", "pushed on: refused");
    const acct = structuredClone(off);
    acct.flags.lone = { state: "ENABLED", variants: { default: false, local: true }, defaultVariant: "default", targeting: { if: [{ in: [{ var: "targetingKey" }, ["someone"]] }, "local", "default"] } };
    eq((await failure(pg, acct)).startsWith("pronto_flags: lone: only the live store has this flag, and it cannot be pushed on for an account (someone)"), true, "on for an account: refused");
    // A change upstream cannot say raises; the same flag already so in live is said when another flag moves.
    const percent = structuredClone(off);
    percent.flags.quiet.targeting = { fractional: [["on", 5], ["off", 95]] };
    eq((await failure(pg, percent)).startsWith("pronto_flags: quiet: a percentage of players cannot be set while the app runs"), true, "a percentage this write adds: refused");
    await put(pg, percent, HOST);
    const w3 = await warned(pg, await withDefault("ads", true, percent));
    eq(w3.some((m) => m.startsWith("pronto_flags: quiet: a percentage")), true, `one that was there: said: ${w3}`);
    await pg.close();
  });

  Deno.test(label("put_both: what upstream cannot say at run time is refused naming the flag where the switch says upstream, said where it says live"), async () => {
    const pg = await opted();
    const doc = await withDefault("ads", false);
    const percent = structuredClone(doc);
    percent.flags.quiet.targeting = { fractional: [["on", 5], ["off", 95]] };
    const accounts = structuredClone(doc);
    accounts.flags.premium.targeting.if[2].in[1] = [ME, OTHER];
    const fresh = structuredClone(doc);
    fresh.flags.quiet.targeting = { if: [{ in: [{ var: "targetingKey" }, [OTHER]] }, "local", "default"] };
    const disabled = structuredClone(doc);
    disabled.flags.quiet.state = "DISABLED";
    const cases: [string, unknown, string][] = [
      ["a percentage", percent, `pronto_flags: quiet: a percentage of players cannot be set while the app runs${NEEDS}`],
      ["a new account that reads differently", accounts, `pronto_flags: premium: an account list that upstream's flag does not have cannot be set while the app runs${NEEDS}`],
      ["an account list that reads differently on a flag upstream has no rule for", fresh, `pronto_flags: quiet: an account list that upstream's flag does not have cannot be set while the app runs${NEEDS}`],
      ["a disabled flag", disabled, `pronto_flags: quiet: a disabled flag cannot be set while the app runs${NEEDS}`],
    ];
    // An account whose answer is the answer for no one needs no rule: the flag has none here and none is asked of upstream.
    fresh.flags.quiet.variants = { default: false, local: false };
    const same_ = structuredClone(doc);
    same_.flags.quiet = { state: "ENABLED", variants: { default: false, local: false }, defaultVariant: "default", targeting: { if: [{ in: [{ var: "targetingKey" }, [OTHER, "text-id"]] }, "local", "default"] } };
    const before = JSON.stringify(await liveDoc(pg));
    await use(pg, "upstream", [ME, OTHER]);
    await both(pg, same_);
    eq((await row(pg, "quiet")).value_overrides, { off: false }, "accounts that read as no one: no rule needed, nothing to say");
    await both(pg, JSON.parse(before));
    fresh.flags.quiet.variants = { default: false, local: true };
    for (const [what, d, message] of cases) {
      eq(await failure(pg, d), message, `${what}: refused, naming the flag`);
      eq([JSON.stringify(await liveDoc(pg)), await row(pg, "ads")], [before, { override_variant: "on", value_overrides: { on: true } }], `${what}: nothing written, ads (which the document also flips) included`);
    }
    await use(pg, "live");
    for (const [what, d, message] of cases) {
      const w = await warned(pg, d);
      eq(w.includes(message), true, `${what}: said, where the switch says live: ${w}`);
      eq([(await liveDoc(pg) as { flags: { ads: { variants: { default: boolean } } } }).flags.ads.variants.default, (await row(pg, "ads")).override_variant], [false, "off"], `${what}: live written, and the flag it can say written`);
      await both(pg, await flagdDoc());
    }
    await pg.close();
  });

  Deno.test(label("put_both: every account is asked, one that is not a UUID too, of both stores"), async () => {
    const pg = await opted();
    const doc = await flagdDoc();
    doc.flags.premium.targeting.if[2].in[1] = ["acct-x", "acct-y"];
    await pg.exec(`UPDATE pronto_flags.definitions SET definition = jsonb_set(definition, '{targeting,if,0,in,1}', '["acct-x","acct-y"]') WHERE key = 'premium'`);
    await both(pg, doc);
    eq((await pg.query("SELECT * FROM pronto_flags.compare_accounts($1::jsonb, $2)", [JSON.stringify(doc), HOST])).rows, [], "both stores answer alike for both accounts");
    await pg.exec(`UPDATE pronto_flags.definitions SET value_overrides = '{"off":false,"on":false}' WHERE key = 'premium'`);
    eq((await pg.query("SELECT flag, subject, difference FROM pronto_flags.compare_accounts($1::jsonb, $2)", [JSON.stringify(doc), HOST])).rows, [
      { flag: "premium", subject: "acct-x", difference: "value differs" },
      { flag: "premium", subject: "acct-y", difference: "value differs" },
    ], "a stray override: found for the accounts the readers cannot be asked about");
    await pg.exec("UPDATE pronto_flags_switch.chosen SET store = 'upstream'");
    const split = structuredClone(doc);
    split.flags.premium.targeting.if[2].in[1] = ["acct-x"];
    eq(await failure(pg, split), `pronto_flags: premium: the accounts upstream's rule names read differently in live${NEEDS}`, "upstream's rule groups two accounts live now reads apart: refused");
    await pg.close();
  });

  Deno.test(label("put_both: upstream missing, unseeded or lacking a flag never fails a push where the switch says live"), async () => {
    const none = await shimDb(null, await cued(OPTED, "flagd.sql") as string);
    const w = await warned(none, await withDefault("quiet", true));
    eq(w, ["pronto_flags: upstream's flags are not in this database; only the live store was written"], "no upstream objects: said");
    eq((await liveDoc(none) as { flags: { quiet: { variants: { default: boolean } } } }).flags.quiet.variants.default, true, "live written");
    await none.close();
    const unseeded = await opted(false);
    const w2 = await warned(unseeded, await withDefault("quiet", true));
    eq(w2.some((m) => m.startsWith("pronto_flags: the stores differ: ")), true, `unseeded: the differences said: ${w2}`);
    eq((await liveDoc(unseeded) as { flags: { quiet: { variants: { default: boolean } } } }).flags.quiet.variants.default, true, "unseeded: live written");
    await unseeded.close();
    const pg = await opted();
    const extra = await withDefault("quiet", true);
    extra.flags.lone = { state: "ENABLED", variants: { on: true, off: false }, defaultVariant: "on" };
    const w3 = await warned(pg, extra);
    eq(w3, ["pronto_flags: the stores differ: lone: only in live"], "a flag only live has, on, while the switch says live: said, the write stands");
    eq(await row(pg, "quiet"), { override_variant: "on", value_overrides: { on: true } }, "its neighbour written");
    await pg.close();
  });

  Deno.test(label("put_both: a failure in either store leaves neither written"), async () => {
    const pg = await opted();
    const before = JSON.stringify(await liveDoc(pg));
    await use(pg, "upstream", [ME, OTHER]);
    await pg.exec(`CREATE FUNCTION pronto_flags.refuse() RETURNS trigger LANGUAGE plpgsql AS $t$ BEGIN RAISE EXCEPTION 'upstream refused'; END $t$;
      CREATE TRIGGER refuse BEFORE UPDATE ON pronto_flags.definitions FOR EACH ROW EXECUTE FUNCTION pronto_flags.refuse()`);
    eq(await failure(pg, await withDefault("quiet", true)), "upstream refused", "refused by upstream's table");
    eq(JSON.stringify(await liveDoc(pg)), before, "live is as it was: the same transaction");
    await pg.exec("DROP TRIGGER refuse ON pronto_flags.definitions");
    await use(pg, "live");
    eq((await warned(pg, await withDefault("quiet", true))).length, 0, "without the trigger it passes");
    await pg.close();
  });

  Deno.test(label("put_both: changed_at moves and upstream's client table follows; no receipts are written"), async () => {
    const pg = await opted();
    if (flavor.real) await pg.exec(`UPDATE pronto_flags.definitions SET definition = jsonb_set(definition, '{metadata}', '{"flagSetId":"client"}') WHERE key = 'ads'`);
    await pg.exec("UPDATE pronto_flags.definitions SET changed_at = 'epoch'");
    await both(pg, await turnedOff("premium", await withDefault("ads", false)));
    eq((await pg.query<{ n: number }>("SELECT count(*)::int AS n FROM pronto_flags.definitions WHERE changed_at > 'epoch'")).rows[0].n, 2, "changed_at moves for the two flags changed alone");
    if (flavor.real) {
      eq((await pg.query("SELECT definition -> 'defaultVariant' AS v FROM public.pronto_client_flags WHERE id = 'ads'")).rows, [{ v: "off" }], "the client flag's published row follows the update");
      eq((await pg.query<{ n: number }>("SELECT count(*)::int AS n FROM pronto_flags.pending_events")).rows[0].n, 0, "no receipt: upstream's audit events are its admin's, not ours");
    }
    await pg.close();
  });

  Deno.test(label("put_both: a release's seed after a flip keeps the override, and a flip survives it"), async () => {
    const pg = await opted();
    await both(pg, await turnedOff("premium", await withDefault("ads", false)));
    await both(pg, await withDefault("banner", "sale", await turnedOff("premium", await withDefault("ads", false))));
    const doc = await cued(OPTED, "flagd.upstream.document");
    const defaults = Object.fromEntries(Object.entries(doc.flags as Record<string, { defaultVariant: string }>).map(([k, f]) => [k, f.defaultVariant]));
    await pg.query("SELECT pronto_flags.seed('r2', $1::jsonb, $2::jsonb)", [JSON.stringify(doc), JSON.stringify(defaults)]);
    eq([await row(pg, "ads"), await row(pg, "premium"), await row(pg, "banner")], [
      { override_variant: "off", value_overrides: { off: false } },
      { override_variant: "off", value_overrides: { off: false, on: false } },
      { override_variant: null, value_overrides: { default: "sale" } },
    ], "the release left every override");
    eq(await diffs(pg, [ME, OTHER]), [], "and the stores still agree");
    await use(pg, "upstream", [ME, OTHER]);
    eq([await on(pg, "ads"), await on(pg, "premium", ME), await value(pg, "banner")], [false, false, "sale"], "readers on upstream read the flip");
    await pg.close();
  });

  Deno.test(label("put_both: only the database's owner calls it, or the helpers it uses"), async () => {
    const pg = await opted();
    await pg.exec("GRANT USAGE ON SCHEMA public TO app_user; SET ROLE app_user");
    for (
      const sql of [
        "SELECT pronto_flags.put_both('{}'::jsonb, 'localhost')",
        "SELECT pronto_flags.sync_upstream('{}'::jsonb, 'localhost', true, false, '{}'::jsonb)",
        "SELECT pronto_flags.compare_accounts('{}'::jsonb, 'localhost')",
        "SELECT pronto_flags.translate('ads', '{}'::jsonb, 'localhost', '{}'::jsonb, 'on')",
        "SELECT pronto_flags.live_eval('{}'::jsonb, 'ads', 'localhost', NULL)",
        "SELECT pronto_flags.accounts_of('{}'::jsonb)",
      ]
    ) eq((await refused(pg, sql)) !== "answered", true, `${sql} refused for an app role`);
    await pg.exec("RESET ROLE");
    await pg.close();
  });
}

Deno.test("a flag value holding the delimiter of the function body reads back at hand", async () => {
  const spec = SPEC.replace('banner: {default: "off", local: "on"}', () => 'banner: {default: "o$f$ff", local: "on$f$ $$ \\\\u0024"}');
  const sql = await exported(spec, "flagd.sql");
  const pg = await db(sql, true);
  eq(await value(pg, "banner"), "on$f$ $$ \\u0024", "the local value, as written");
  await pg.close();
});
