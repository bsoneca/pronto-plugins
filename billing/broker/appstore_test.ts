// The App Store as a source of entitlements (appstore.ts, main.ts), against a chain of the test's own standing in for Apple's, a
// stand-in for Apple's Server API, and two tenants this test serves. The payloads are shaped as Apple documents them
// (appstore_fixture.ts); none of it is Apple's, so none of it holds a real key.
import { brokerKeys, type Entitlement, verifyEntitlement } from "../entitlement.ts";
import { Refused } from "../shared.ts";
import { fakeStripe } from "./fake.ts";
import { bodyLimitOf, endpointRefusal, stripe as stripeClient, withCappedBody } from "./stripe.ts";
import { broker, twoModes } from "./main.ts";
import { type AppStoreConfig, appstore, appstoreConfigFrom, checkSandboxApps, heldOf, importApiKey, merged, rawSignature, verifySigned } from "./appstore.ts";
import { MemoryStore } from "./store.ts";
import { RULES } from "../rules.ts";
import { apiKeyPem, type Chain, makeChain, notification, transaction } from "./appstore_fixture.ts";

function assertEquals(a: unknown, b: unknown, m = "") {
  if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m} expected ${JSON.stringify(b)}, got ${JSON.stringify(a)}`);
}

const ISSUER = "http://localhost:28463";
const A = "https://a.example", B = "https://b.example";
const ANA = "00000000-0000-4000-8000-00000000000a";
const BEA = "00000000-0000-4000-8000-00000000000b";
const BUNDLE = "com.example.chess", OTHER_BUNDLE = "com.example.other";
const PREMIUM = "com.example.chess.premium.monthly", GOLD = "com.example.chess.gold.100";
const DAY = 86_400_000;

const chain = await makeChain();
const rogue = await makeChain();
const key = await apiKeyPem();

interface Held { status: number; tx: Record<string, unknown>; renewal?: Record<string, unknown>; renewalSigner?: Chain }

async function setup(o: { sandbox?: boolean; off?: boolean; tunnel?: boolean; doorAsked?: boolean } = {}) {
  const config: AppStoreConfig = {
    apps: [{ bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "analysis" }, sandbox: o.sandbox === true }, { bundleId: OTHER_BUNDLE, tenant: B, products: { [PREMIUM]: "analysis" }, sandbox: false }],
    roots: [chain.rootPem], issuerId: "11111111-2222-3333-4444-555555555555", keyId: "TESTKEY123", key: await importApiKey(key),
  };
  // What Apple's Server API answers for a subscription, by its original transaction id, and what it was asked with.
  const apple = { held: new Map<string, Held[]>(), calls: [] as { host: string; id: string; jwt: Record<string, unknown>; head: Record<string, unknown> }[], down: 0 };
  const tenants = new Map<string, { got: Entitlement[]; refuse?: boolean }>([[A, { got: [] }], [B, { got: [] }]]);
  const fake = fakeStripe(ISSUER);
  const door = stripeClient({ door: `${ISSUER}/door/stripe`, fetcher: ((u: string | URL | Request, init?: RequestInit) => fake.handle(new Request(u, init))!) as typeof fetch });
  const decode = (part: string) => JSON.parse(atob(part.replace(/-/g, "+").replace(/_/g, "/")));
  const fetcher = (async (input: string | URL | Request, init?: RequestInit) => {
    const url = new URL(input instanceof Request ? input.url : input);
    if (url.origin === ISSUER) return await handler(new Request(url, init));
    const host = url.host;
    if (host === "api.storekit.itunes.apple.com" || host === "api.storekit-sandbox.itunes.apple.com") {
      const jwt = String((init?.headers as Record<string, string>).authorization).replace("Bearer ", "").split(".");
      const id = decodeURIComponent(url.pathname.split("/").at(-1)!);
      apple.calls.push({ host, id, jwt: decode(jwt[1]), head: decode(jwt[0]) });
      if (apple.down) return new Response("down", { status: apple.down });
      const last = await Promise.all((apple.held.get(id) ?? []).map(async (h) => ({
        status: h.status, originalTransactionId: id, signedTransactionInfo: await chain.sign(h.tx),
        ...(h.renewal ? { signedRenewalInfo: await (h.renewalSigner ?? chain).sign(h.renewal) } : {}),
      })));
      return Response.json({ environment: host.includes("sandbox") ? "Sandbox" : "Production", bundleId: BUNDLE, data: last.length ? [{ subscriptionGroupIdentifier: "1", lastTransactions: last }] : [] });
    }
    const t = tenants.get(url.origin);
    if (!t) throw new TypeError("connection refused");
    if (url.pathname === "/billing/events") {
      try {
        const e = await verifyEntitlement(String(init?.body), { issuer: ISSUER, tenant: url.origin, keys });
        if (t.refuse) return new Response("refused", { status: 400 });
        t.got.push(e);
        return new Response(null, { status: 204 });
      } catch (e) {
        if (e instanceof Refused) return new Response(e.message, { status: 400 });
        throw e;
      }
    }
    return new Response("", { status: 404 });
  }) as typeof fetch;
  const store = new MemoryStore();
  const handler = await broker({ issuer: ISSUER, secret: "s".repeat(32), stripe: door, webhookSecret: fake.webhookSecret, fetcher, cacheMs: 0, store, tunnelAddress: o.tunnel, doorAsked: o.doorAsked, ...(o.off ? {} : { appstore: config }) });
  const keys = brokerKeys(ISSUER, fetcher, 0);
  const post = (path: string, body: unknown) => handler(new Request(`${ISSUER}${path}`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(body) }));
  // A POST on a connection from `from`, with the headers given.
  const send = (path: string, headers: Record<string, string>, from: string) => handler(
    new Request(`${ISSUER}${path}`, { method: "POST", headers: { "content-type": "application/json", ...headers }, body: JSON.stringify({ tenant: A, account: ANA }) }),
    { remoteAddr: { transport: "tcp", hostname: from, port: 1 } } as Deno.ServeHandlerInfo,
  ).then(async (r) => { await r.body?.cancel(); return r.status; });
  const claim = async (tx: Record<string, unknown>, over: Record<string, unknown> = {}, signer: Chain = chain) =>
    post("/appstore/transaction", { tenant: A, account: ANA, transaction: await signer.sign(tx), ...over });
  const note = async (n: Record<string, unknown>, signer: Chain = chain) => post("/appstore", { signedPayload: await signer.sign(n) });
  // Apple holds a subscription: the transaction as its server answers it, and its status.
  const hold = (id: string, status: number, tx: Record<string, unknown>, extra: Partial<Held> = {}) => apple.held.set(id, [{ status, tx, ...extra }]);
  return { config, apple, tenants, post, send, claim, note, hold, handler, fake, keys, store, fetcher };
}

// The client-address limits of the routes anyone can reach: a minute's calls for each address, by the tunnel's
// cf-connecting-ip with the setting, else by the last X-Forwarded-For entry; the connection's address when there is none.
for (const [path, per, plain] of [["/checkout", 60, 20], ["/probe", 60, 20], ["/route", RULES.routeLimits.perClient, RULES.routeLimits.perClient], ["/appstore/transaction", 60, 20], ["/appstore", 120, 120], ["/trial/checkout", 180, 60]] as const) {
  Deno.test(`${path}: the limit is keyed on the client address, by the tunnel setting`, async () => {
    const on = await setup({ tunnel: true, doorAsked: true });
    const fill = async (s: typeof on, headers: Record<string, string>, from: string, n: number = per) => {
      for (let i = 0; i < n; i++) assertEquals((await s.send(path, headers, from)) === 429, false, `call ${i + 1}`);
    };
    // With the setting: cf-connecting-ip is the key; X-Forwarded-For is not read.
    await fill(on, { "cf-connecting-ip": "1.1.1.1", "x-forwarded-for": "10.0.0.7" }, "10.0.0.1");
    assertEquals(await on.send(path, { "cf-connecting-ip": "1.1.1.1", "x-forwarded-for": "10.0.0.8" }, "10.0.0.2"), 429, "same address, other forwarded-for and connection");
    assertEquals((await on.send(path, { "cf-connecting-ip": "2.2.2.2", "x-forwarded-for": "10.0.0.7" }, "10.0.0.1")) === 429, false, "another address");
    // Two addresses in one header are no address: the connection's is the key. Without a header, the connection's is the key.
    const conn = await setup({ tunnel: true, doorAsked: true });
    await fill(conn, {}, "8.8.8.8");
    assertEquals(await conn.send(path, { "cf-connecting-ip": "1.1.1.1, 2.2.2.2" }, "8.8.8.8"), 429, "the connection's address is spent");
    assertEquals((await conn.send(path, { "cf-connecting-ip": "1.1.1.1, 2.2.2.2" }, "8.8.4.4")) === 429, false, "another connection");
    // Without the setting: the last X-Forwarded-For entry is the key; cf-connecting-ip is not read.
    const off = await setup({ doorAsked: true });
    await fill(off, { "x-forwarded-for": "7.7.7.7, 10.0.0.7", "cf-connecting-ip": "3.3.3.3" }, "10.0.0.1", plain);
    assertEquals(await off.send(path, { "x-forwarded-for": "6.6.6.6, 10.0.0.7", "cf-connecting-ip": "4.4.4.4" }, "10.0.0.2"), 429, "same last entry");
    assertEquals((await off.send(path, { "x-forwarded-for": "7.7.7.7, 10.0.0.9", "cf-connecting-ip": "3.3.3.3" }, "10.0.0.1")) === 429, false, "another last entry");
    const bare = await setup({ doorAsked: true });
    await fill(bare, {}, "9.9.9.9", plain);
    assertEquals(await bare.send(path, {}, "9.9.9.9"), 429, "no header: the connection's address");
  });
}

const live = (id: string, over: Partial<Parameters<typeof transaction>[0]> = {}) => transaction({ transactionId: id, appAccountToken: ANA, ...over });

Deno.test("a player's purchase is checked, read again from Apple, and the tenant alone is told", async () => {
  const { apple, tenants, claim, hold } = await setup();
  const tx = live("2000000000000001");
  hold("2000000000000001", 1, tx);
  const res = await claim(tx);
  assertEquals(res.status, 200, await res.clone().text());
  const body = await res.json();
  assertEquals([body.ok, body.plan, body.active, body.through], [true, "analysis", true, Math.floor((tx.expiresDate as number) / 1000)]);
  const [got] = tenants.get(A)!.got;
  assertEquals([got.account, got.plan, got.active, got.through], [ANA, "analysis", true, body.through]);
  assertEquals(tenants.get(B)!.got.length, 0, "the other tenant hears nothing");
  // Apple was asked, as the operator's key, for this bundle, in production.
  const [call] = apple.calls;
  assertEquals([call.host, call.id, call.head.alg, call.head.kid, call.jwt.iss, call.jwt.aud, call.jwt.bid], [
    "api.storekit.itunes.apple.com", "2000000000000001", "ES256", "TESTKEY123", "11111111-2222-3333-4444-555555555555", "appstoreconnect-v1", BUNDLE]);
  assertEquals((call.jwt.exp as number) - (call.jwt.iat as number) <= 300, true, "a token that lives minutes");
});

Deno.test("a transaction taken once is not taken again", async () => {
  const { tenants, claim, hold } = await setup();
  const tx = live("2000000000000002");
  hold("2000000000000002", 1, tx);
  assertEquals((await claim(tx)).status, 200);
  const again = await claim(tx);
  assertEquals([again.status, (await again.json()).error], [409, "replayed"]);
  assertEquals(tenants.get(A)!.got.length, 1, "no second entitlement");
});

Deno.test("a client's claim is only a pointer: what Apple does not confirm holds nothing, and may be tried again", async () => {
  const { tenants, claim, hold, apple } = await setup();
  const tx = live("2000000000000003");
  hold("2000000000000003", 2, tx); // Apple: expired
  const res = await claim(tx);
  assertEquals([res.status, (await res.json()).error], [409, "not active at the App Store"]);
  assertEquals(tenants.get(A)!.got.every((e) => !e.active), true, "nothing active was pushed");
  hold("2000000000000003", 1, tx);
  assertEquals((await claim(tx)).status, 200, "the claim was given back, not spent");
  assertEquals(apple.calls.length, 2);
  // Apple knowing nothing of it (a claim for a subscription it has no record of) holds nothing either.
  const unknown = await claim(live("2000000000000004"));
  assertEquals(unknown.status, 409);
  const got = tenants.get(A)!.got;
  assertEquals([got.length, got[2].active, got[2].through], [3, true, got[1].through], "the confirmed subscription still holds");
  hold("2000000000000004", 1, tx);
  assertEquals((await claim(live("2000000000000004"))).status, 409, "a different signed original cannot confirm the claim");
});

Deno.test("what is not Apple's, or not for this tenant, account or environment, is refused before Apple is asked", async () => {
  const { tenants, claim, hold, apple, post } = await setup();
  const tx = live("2000000000000005");
  hold("2000000000000005", 1, tx);
  const refused = async (label: string, res: Response, status: number, error?: string) => {
    const body = await res.json();
    assertEquals([label, res.status, error === undefined ? body.error !== undefined : body.error], [label, status, error === undefined ? true : error]);
  };
  await refused("a chain of another root", await claim(tx, {}, rogue), 403, "signed data refused: not Apple's root");
  // A payload altered after Apple signed it: the premium it claims was never bought.
  const good = await chain.sign(tx);
  const [h, , s] = good.split(".");
  const forged = `${h}.${btoa(JSON.stringify({ ...tx, expiresDate: Date.now() + 999 * DAY })).replace(/=+$/, "").replace(/\+/g, "-").replace(/\//g, "_")}.${s}`;
  await refused("a payload altered", await post("/appstore/transaction", { tenant: A, account: ANA, transaction: forged }), 403, "signed data refused: signature");
  await refused("alg none", await claim(tx, {}, { ...chain, sign: (p) => chain.sign(p, { alg: "none" }) }), 403, "signed data refused: algorithm");
  await refused("not a JWS", await post("/appstore/transaction", { tenant: A, account: ANA, transaction: "a.b" }), 400);
  await refused("no transaction", await post("/appstore/transaction", { tenant: A, account: ANA }), 400);
  await refused("another bundle", await claim(live("2000000000000006", { bundleId: "com.attacker.app" })), 403, "bundle refused");
  await refused("a bundle of another tenant", await claim(live("2000000000000007", { bundleId: OTHER_BUNDLE })), 403, "bundle refused");
  await refused("a sandbox purchase at a live app", await claim(live("2000000000000008", { environment: "Sandbox" })), 403, "environment refused");
  await refused("a local StoreKit test", await claim(live("2000000000000009", { environment: "Xcode" })), 403, "environment refused");
  await refused("a product that is no plan", await claim(live("2000000000000010", { productId: GOLD })), 400, "product refused");
  await refused("another account's purchase", await claim(live("2000000000000011", { appAccountToken: BEA })), 403, "the transaction is another account's");
  await refused("a purchase with no account named", await claim(live("2000000000000012", { appAccountToken: null })), 403, "the transaction is another account's");
  await refused("a revoked one", await claim(live("2000000000000013", { revocationDate: Date.now() - 1000 })), 409, "revoked");
  await refused("an expired one", await claim(live("2000000000000014", { expiresDate: Date.now() - 1000 })), 409, "expired");
  await refused("a tenant that is not the bundle's", await claim(tx, { tenant: B }), 403, "bundle refused");
  assertEquals([apple.calls.length, tenants.get(A)!.got.length, tenants.get(B)!.got.length], [0, 0, 0], "nothing asked of Apple, nothing pushed");
});

Deno.test("a sandbox app counts sandbox purchases, and asks Apple's sandbox", async () => {
  const { apple, tenants, claim, hold } = await setup({ sandbox: true });
  const tx = live("2000000000000020", { environment: "Sandbox" });
  hold("2000000000000020", 1, tx);
  assertEquals((await claim(tx)).status, 200);
  assertEquals(apple.calls[0].host, "api.storekit-sandbox.itunes.apple.com");
  assertEquals(tenants.get(A)!.got.length, 1);
});

Deno.test("the old held value survives until a refresh, then cannot revive a lapsed plan", async () => {
  const { store, config, fetcher, claim } = await setup();
  const apps = appstore({ store, config, fetcher });
  const through = Math.floor((Date.now() + 180 * DAY) / 1000);
  await store.remember("appstore held", `${A} ${ANA} analysis`, 180 * DAY, JSON.stringify({ through }));
  assertEquals(await apps.heldBy(A, ANA, "analysis"), { active: true, through });
  assertEquals((await claim(live("2000000000000023"))).status, 409);
  assertEquals(await apps.heldBy(A, ANA, "analysis"), { active: false, through: 0 });
  assertEquals(await store.recall("appstore held", `${A} ${ANA} analysis`), null);
});

Deno.test("one subscription expiring leaves another for the same plan until its own revocation", async () => {
  const { tenants, claim, note, hold, apple } = await setup();
  const a = "2000000000000021", b = "2000000000000022";
  const end = Date.now() + 30 * DAY;
  const first = live(a, { expiresDate: end }), second = live(b, { expiresDate: end + DAY });
  hold(a, 1, first);
  hold(b, 1, second);
  assertEquals((await claim(second)).status, 200);
  assertEquals((await claim(first)).status, 200);
  const got = tenants.get(A)!.got;
  assertEquals(got[1].through, Math.floor((end + DAY) / 1000), "a shorter subscription cannot shorten the plan");
  hold(b, 2, second);
  assertEquals((await note(notification({ type: "EXPIRED", uuid: "end-b", signedTransactionInfo: await chain.sign(second) }))).status, 200);
  assertEquals([got.length, got[2].active, got[2].through], [3, true, Math.floor(end / 1000)]);
  // A response can name both subscriptions. Never cache the first's time under the second's id.
  apple.held.get(b)!.push({ status: 1, tx: first });
  assertEquals((await note(notification({ type: "EXPIRED", uuid: "again-b", signedTransactionInfo: await chain.sign(second) }))).status, 200);
  hold(a, 5, first);
  assertEquals((await note(notification({ type: "REVOKE", uuid: "end-a", signedTransactionInfo: await chain.sign(first) }))).status, 200);
  assertEquals([got.length, got[4].active, got[4].through], [5, false, 0]);
  // B's stale answer still lists A as active. It cannot undo A's own revocation.
  assertEquals((await note(notification({ type: "EXPIRED", uuid: "late-b", signedTransactionInfo: await chain.sign(second) }))).status, 200);
  assertEquals([got.length, got[5].active, got[5].through], [6, false, 0]);
});

Deno.test("Apple's notifications renew, expire, refund and revoke, each read again from Apple", async () => {
  const { tenants, claim, note, hold } = await setup();
  const got = () => tenants.get(A)!.got;
  const first = live("2000000000000030", { expiresDate: Date.now() + 30 * DAY });
  hold("2000000000000030", 1, first);
  assertEquals((await claim(first)).status, 200);
  assertEquals([got().length, got().at(-1)!.active], [1, true]);
  // A renewal: the subscription now runs a month longer.
  const renewed = live("2000000000000031", { originalTransactionId: "2000000000000030", expiresDate: Date.now() + 60 * DAY });
  hold("2000000000000030", 1, renewed);
  let res = await note(notification({ type: "DID_RENEW", uuid: "n-renew", signedTransactionInfo: await chain.sign(renewed) }));
  assertEquals([res.status, (await res.json()).delivered], [200, "n-renew"]);
  assertEquals([got().length, got().at(-1)!.active, got().at(-1)!.through], [2, true, Math.floor((renewed.expiresDate as number) / 1000)]);
  // Apple sends it again (it does until it is answered): taken once.
  res = await note(notification({ type: "DID_RENEW", uuid: "n-renew", signedTransactionInfo: await chain.sign(renewed) }));
  assertEquals([res.status, (await res.json()).duplicate], [200, "n-renew"]);
  assertEquals(got().length, 2, "a duplicate pushes nothing");
  // A refund: Apple's record of the subscription shows the transaction revoked.
  const refunded = live("2000000000000031", { originalTransactionId: "2000000000000030", expiresDate: renewed.expiresDate as number, revocationDate: Date.now() - 1000 });
  hold("2000000000000030", 5, refunded);
  res = await note(notification({ type: "REFUND", uuid: "n-refund", signedTransactionInfo: await chain.sign(refunded) }));
  assertEquals(res.status, 200);
  assertEquals([got().length, got().at(-1)!.active, got().at(-1)!.through], [3, false, 0]);
  // Restored (a refund reversed), then revoked through Family Sharing's end, then expired: each is what Apple says.
  hold("2000000000000030", 1, renewed);
  await note(notification({ type: "REFUND_REVERSED", uuid: "n-rev", signedTransactionInfo: await chain.sign(renewed) }));
  assertEquals(got().at(-1)!.active, true);
  hold("2000000000000030", 5, refunded);
  await note(notification({ type: "REVOKE", uuid: "n-revoke", signedTransactionInfo: await chain.sign(refunded) }));
  assertEquals(got().at(-1)!.active, false);
  hold("2000000000000030", 1, renewed);
  await note(notification({ type: "SUBSCRIBED", subtype: "RESUBSCRIBE", uuid: "n-sub", signedTransactionInfo: await chain.sign(renewed) }));
  hold("2000000000000030", 2, renewed);
  await note(notification({ type: "EXPIRED", subtype: "VOLUNTARY", uuid: "n-expired", signedTransactionInfo: await chain.sign(renewed) }));
  assertEquals([got().at(-1)!.active, got().at(-1)!.through], [false, 0]);
  // Each entitlement newer than the one before it.
  const vers = got().map((e) => e.ver);
  assertEquals(vers.every((v, i) => i === 0 || v > vers[i - 1]), true);
});

Deno.test("a notification is believed only as Apple's, for a bundle the operator ties to a tenant", async () => {
  const { tenants, note, hold, post } = await setup();
  const tx = live("2000000000000040");
  hold("2000000000000040", 1, tx);
  const signedTx = await chain.sign(tx);
  const body = async (r: Response) => (await r.json()).error as string;
  let res = await note(notification({ type: "DID_RENEW", uuid: "n-1", signedTransactionInfo: signedTx }), rogue);
  assertEquals([res.status, await body(res)], [403, "signed data refused: not Apple's root"]);
  res = await note(notification({ type: "DID_RENEW", uuid: "n-2", signedTransactionInfo: await rogue.sign(tx) }));
  assertEquals(res.status, 403, "a genuine envelope around a forged transaction");
  res = await note(notification({ type: "DID_RENEW", uuid: "n-3", signedTransactionInfo: signedTx, bundleId: "com.attacker.app" }));
  assertEquals([res.status, await body(res)], [403, "bundle refused"]);
  res = await note(notification({ type: "DID_RENEW", uuid: "n-4", signedTransactionInfo: signedTx, environment: "Sandbox" }));
  assertEquals([res.status, await body(res)], [403, "environment refused"]);
  res = await note(notification({ type: "DID_RENEW", uuid: "n-5", signedTransactionInfo: await chain.sign(live("2000000000000041", { bundleId: OTHER_BUNDLE })) }));
  assertEquals(res.status, 403, "an envelope for one bundle around a transaction of another");
  res = await post("/appstore", { signedPayload: 5 });
  assertEquals(res.status, 400);
  res = await post("/appstore", "not an object");
  assertEquals(res.status, 400);
  assertEquals(tenants.get(A)!.got.length, 0, "nothing was pushed for any of them");
  // Types that change no subscription, and a purchase that names no account, are answered 200 and ignored.
  res = await note(notification({ type: "TEST", uuid: "n-test" }));
  assertEquals([res.status, (await res.json()).ignored], [200, "TEST"]);
  res = await note(notification({ type: "DID_RENEW", uuid: "n-6", signedTransactionInfo: await chain.sign(live("2000000000000042", { appAccountToken: null })) }));
  assertEquals([res.status, (await res.json()).ignored], [200, "not a pronto subscription"]);
  res = await note(notification({ type: "DID_RENEW", uuid: "n-7", signedTransactionInfo: await chain.sign(live("2000000000000043", { productId: GOLD })) }));
  assertEquals(res.status, 200);
  assertEquals(tenants.get(A)!.got.length, 0);
});

Deno.test("Apple down, or a tenant that will not take it, answers non-2xx and leaves the retry its turn", async () => {
  const { tenants, apple, claim, note, hold } = await setup();
  const tx = live("2000000000000050");
  hold("2000000000000050", 1, tx);
  apple.down = 503;
  let res = await claim(tx);
  assertEquals([res.status, (await res.json()).error], [502, "the App Store is unavailable"]);
  apple.down = 0;
  tenants.get(A)!.refuse = true;
  res = await claim(tx);
  assertEquals(res.status, 502, "a tenant that refuses it");
  tenants.get(A)!.refuse = false;
  assertEquals((await claim(tx)).status, 200, "neither spent the transaction");
  // A notification the same: Apple sends it again, and it lands once the cause has passed.
  const n = notification({ type: "DID_RENEW", uuid: "n-retry", signedTransactionInfo: await chain.sign(tx) });
  apple.down = 500;
  assertEquals((await note(n)).status, 502);
  apple.down = 0;
  assertEquals((await note(n)).status, 200);
  assertEquals(tenants.get(A)!.got.length, 2);
});

Deno.test("what the App Store holds is not lapsed by Stripe's side of the same account", async () => {
  const { tenants, claim, hold, post } = await setup();
  const tx = live("2000000000000060");
  hold("2000000000000060", 1, tx);
  assertEquals((await claim(tx)).status, 200);
  const first = tenants.get(A)!.got[0];
  // The tenant reads it again (resync, with the token it was given): Stripe holds nothing for the account, Apple does.
  const res = await post("/resync", { tenant: A, account: ANA, manage: first.manage, plan: "analysis" });
  assertEquals(res.status, 200);
  // The token's own claims (the tenant checks its signature in production, as every entitlement's is checked above).
  const claims = JSON.parse(atob((await res.json()).token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/")));
  assertEquals([claims.status, claims.through, claims.plan], ["active", first.through, "analysis"]);
  // Both hold, to the later end; one holding, that one; neither, nothing.
  assertEquals(merged({ active: true, through: 10 }, { active: true, through: 20 }), { active: true, through: 20, renews: false });
  assertEquals(merged({ active: false, through: 0 }, { active: true, through: 20 }), { active: true, through: 20, renews: false });
  assertEquals(merged({ active: true, through: 10 }, { active: false, through: 0 }), { active: true, through: 10, renews: false });
  assertEquals(merged({ active: false, through: 0 }, null), { active: false, through: 0, renews: false });
  // Stripe's word that the plan renews counts only where Stripe's end is the held one; the App Store's never says it.
  assertEquals(merged({ active: true, through: 10, renews: true }, null), { active: true, through: 10, renews: true });
  assertEquals(merged({ active: true, through: 10, renews: true }, { active: true, through: 20 }), { active: true, through: 20, renews: false });
  assertEquals(merged({ active: true, through: 20, renews: true }, { active: true, through: 10 }), { active: true, through: 20, renews: true });
  assertEquals(merged({ active: true, through: 20, renews: true }, { active: true, through: 20 }), { active: true, through: 20, renews: true });
  assertEquals(merged({ active: false, through: 0, renews: true }, null), { active: false, through: 0, renews: false });
});

Deno.test("the App Store is inert until configured: its paths are no endpoints", async () => {
  const { post, tenants } = await setup({ off: true });
  for (const path of ["/appstore", "/appstore/transaction"]) {
    const res = await post(path, { signedPayload: "x", transaction: "x", tenant: A, account: ANA });
    assertEquals([path, res.status], [path, 404]);
  }
  assertEquals(tenants.get(A)!.got.length, 0);
});

Deno.test("signed data: Apple's chain only, valid now, with Apple's extensions on the certificates that sign", async () => {
  const payload = { transactionId: "1", n: 1 };
  // A little ahead: a certificate openssl made starts at the second it was made.
  const now = Date.now() + 10_000;
  assertEquals(await verifySigned(await chain.sign(payload), [chain.rootPem], now), payload);
  const refuses = async (jws: string, roots: string[], at: number, why: string) => {
    try {
      await verifySigned(jws, roots, at);
    } catch (e) {
      assertEquals((e as Error).message, `signed data refused: ${why}`);
      return;
    }
    throw new Error(`${why}: not refused`);
  };
  await refuses(await chain.sign(payload), [rogue.rootPem], now, "not Apple's root");
  await refuses(await chain.sign(payload), [chain.rootPem], now + 60 * DAY, "a certificate is not valid now");
  await refuses(await chain.sign(payload), [chain.rootPem], now - 60 * DAY, "a certificate is not valid now");
  await refuses(await chain.sign(payload, { x5c: ["AAAA"] }), [chain.rootPem], now, "certificate chain");
  await refuses(await chain.sign(payload, { x5c: undefined, alg: "RS256" }), [chain.rootPem], now, "algorithm");
  // A leaf the intermediate issued without Apple's leaf extension (any developer certificate is one) signs nothing.
  const plain = await makeChain({ leafExtension: false });
  await refuses(await plain.sign(payload), [plain.rootPem], now, "not Apple's signing certificates");
  const noIntermediate = await makeChain({ intermediateExtension: false });
  await refuses(await noIntermediate.sign(payload), [noIntermediate.rootPem], now, "not Apple's signing certificates");
  // A signature by another key than the leaf's, under a good chain.
  const other = await rogue.sign(payload);
  const forged = `${(await chain.sign(payload)).split(".").slice(0, 2).join(".")}.${other.split(".")[2]}`;
  await refuses(forged, [chain.rootPem], now, "signature");
});

Deno.test("what an operator sets, and what it must set together", async () => {
  const env = (o: Record<string, string>) => (k: string) => o[k];
  assertEquals(await appstoreConfigFrom(env({})), undefined, "unset: off");
  const apps = JSON.stringify([{ bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "analysis" } }]);
  const whole = { APPSTORE_APPS: apps, APPSTORE_ROOTS: chain.rootPem, APPSTORE_ISSUER_ID: "i", APPSTORE_KEY_ID: "k", APPSTORE_KEY: key };
  const config = (await appstoreConfigFrom(env(whole)))!;
  assertEquals([config.apps, config.roots.length], [[{ bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "analysis" }, sandbox: false }], 1]);
  const fails = async (o: Record<string, string>, why: RegExp) => {
    try {
      await appstoreConfigFrom(env(o));
    } catch (e) {
      if (!why.test((e as Error).message)) throw new Error(`wrong failure: ${(e as Error).message}`);
      return;
    }
    throw new Error(`accepted: ${JSON.stringify(Object.keys(o))}`);
  };
  await fails({ APPSTORE_APPS: apps }, /APPSTORE_ROOTS, APPSTORE_ISSUER_ID, APPSTORE_KEY_ID, APPSTORE_KEY must be too/);
  await fails({ ...whole, APPSTORE_APPS: "nope" }, /JSON list/);
  await fails({ ...whole, APPSTORE_APPS: "[]" }, /at least one app/);
  await fails({ ...whole, APPSTORE_APPS: JSON.stringify([{ bundleId: BUNDLE, tenant: "http://a.example", products: { [PREMIUM]: "analysis" } }]) }, /https origin/);
  await fails({ ...whole, APPSTORE_APPS: JSON.stringify([{ bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "Not A Plan" } }]) }, /not a product id mapped to a plan id/);
  await fails({ ...whole, APPSTORE_APPS: JSON.stringify([{ bundleId: BUNDLE, tenant: A, products: {} }]) }, /products maps/);
  await fails({ ...whole, APPSTORE_APPS: JSON.stringify([{ bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "a" } }, { bundleId: BUNDLE, tenant: B, products: { [PREMIUM]: "a" } }]) }, /bundle id twice/);
  await fails({ ...whole, APPSTORE_ROOTS: "no certificate here" }, /root certificates/);
  // A key that is no P-256 .p8 stops the broker at start, not at the first purchase (L4).
  await fails({ ...whole, APPSTORE_KEY: "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----" }, /APPSTORE_KEY is an App Store Connect \.p8/);
  await fails({ ...whole, APPSTORE_KEY: "p" }, /APPSTORE_KEY is an App Store Connect \.p8/);
});

Deno.test("an account holds a plan only through a transaction of it, bought for the account, in an active subscription", () => {
  const app = { bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "analysis", [GOLD]: "gold" }, sandbox: false };
  const base = { originalTransactionId: "o", bundleId: BUNDLE, environment: "Production", revocationDate: null };
  const at = Date.now();
  const tx = (over: object) => ({ transactionId: "t", productId: PREMIUM, appAccountToken: ANA, expiresDate: at + DAY, status: 1, ...base, ...over }) as Parameters<typeof heldOf>[0][number];
  assertEquals(heldOf([tx({})], app, ANA, "analysis", at), { active: true, through: Math.floor((at + DAY) / 1000) });
  assertEquals(heldOf([tx({}), tx({ expiresDate: at + 3 * DAY })], app, ANA, "analysis", at).through, Math.floor((at + 3 * DAY) / 1000), "the later end");
  for (const [why, over] of [["expired", { status: 2 }], ["in billing retry", { status: 3 }], ["revoked", { status: 5 }], ["revoked transaction", { revocationDate: at - 1 }],
    ["ended", { expiresDate: at - 1 }], ["no end", { expiresDate: null }], ["another account", { appAccountToken: BEA }], ["another plan", { productId: GOLD }]] as const) {
    assertEquals([why, heldOf([tx(over)], app, ANA, "analysis", at)], [why, { active: false, through: 0 }]);
  }
});

Deno.test("the App Store's paths exist only where it is configured, and read the body a certificate chain needs", async () => {
  for (const path of ["/appstore", "/appstore/transaction"]) {
    assertEquals([endpointRefusal("POST", path, false)?.status, endpointRefusal("POST", path, false, true)?.status, endpointRefusal("GET", path, false, true)?.status], [404, undefined, 405]);
    assertEquals([bodyLimitOf("POST", path), bodyLimitOf("GET", path)], [16384, undefined]);
    // Before a broker is chosen (twoModes): an oversized body is a 413 only where the path exists, else a 404 unread.
    const big = () => new Request(`${ISSUER}${path}`, { method: "POST", body: "x".repeat(16385) });
    assertEquals([(await withCappedBody(big(), false) as Response).status, (await withCappedBody(big(), false, true) as Response).status], [404, 413]);
  }
});

// A certificate's extensions are read by their extnID: the same bytes inside another extension's value (which a requester
// may choose) are no Apple extension. The review's proof of concept (oidsubj.ts), as a chain of the test's own.
Deno.test("Apple's extension is the certificate's own extension, not its bytes found anywhere in it", async () => {
  const payload = { transactionId: "1" };
  const now = Date.now() + 10_000;
  const hidden = await makeChain({ leafOidHidden: true });
  try {
    await verifySigned(await hidden.sign(payload), [hidden.rootPem], now);
    throw new Error("accepted a leaf whose Apple OID bytes sit in another extension's value");
  } catch (e) {
    assertEquals((e as Error).message, "signed data refused: not Apple's signing certificates");
  }
  // The genuine extension still passes.
  assertEquals(await verifySigned(await chain.sign(payload), [chain.rootPem], now), payload);
});

Deno.test("only a CA signs a certificate: a leaf that is a CA, an intermediate that is none, and a path too long are refused", async () => {
  const payload = { transactionId: "1" };
  const now = Date.now() + 10_000;
  const refused = async (c: Chain, why: string) => {
    try {
      await verifySigned(await c.sign(payload), [c.rootPem], now);
    } catch (e) {
      assertEquals((e as Error).message, `signed data refused: ${why}`);
      return;
    }
    throw new Error(`${why}: accepted`);
  };
  await refused(await makeChain({ leafIsCa: true }), "certificate constraints");
  await refused(await makeChain({ intermediateIsCa: false }), "certificate constraints");
  // The root allows no CA below it, but the chain has the intermediate; the intermediate allows none below itself, and the leaf is no CA.
  await refused(await makeChain({ rootPathLen: 0 }), "certificate constraints");
  const tight = await makeChain({ intermediatePathLen: 0, rootPathLen: 1 });
  assertEquals(await verifySigned(await tight.sign(payload), [tight.rootPem], now), payload);
});

Deno.test("a player in Apple's grace period keeps the plan to the grace's end, read from signed renewal info", async () => {
  const { tenants, claim, note, hold, apple } = await setup();
  const got = () => tenants.get(A)!.got;
  const tx = live("2000000000000070", { expiresDate: Date.now() - 1000 });
  const grace = Date.now() + 10 * DAY;
  // A claim for a transaction that has ended is refused as expired, as ever; a notification of the failed renewal is taken, in grace.
  hold("2000000000000070", 4, tx, { renewal: { gracePeriodExpiresDate: grace, environment: "Production" } });
  let res = await note(notification({ type: "DID_FAIL_TO_RENEW", subtype: "GRACE_PERIOD", uuid: "n-grace", signedTransactionInfo: await chain.sign(tx) }));
  assertEquals(res.status, 200, await res.clone().text());
  assertEquals([got().at(-1)!.active, got().at(-1)!.through], [true, Math.floor(grace / 1000)]);
  // Without renewal info (Apple did not say when it ends), or past it, or its renewal info not Apple's: nothing is held.
  hold("2000000000000070", 4, tx);
  await note(notification({ type: "DID_FAIL_TO_RENEW", uuid: "n-g2", signedTransactionInfo: await chain.sign(tx) }));
  assertEquals(got().at(-1)!.active, false, "no end given");
  hold("2000000000000070", 4, tx, { renewal: { gracePeriodExpiresDate: Date.now() - 1000 } });
  await note(notification({ type: "DID_FAIL_TO_RENEW", uuid: "n-g3", signedTransactionInfo: await chain.sign(tx) }));
  assertEquals(got().at(-1)!.active, false, "the grace ended");
  const before = got().length;
  hold("2000000000000070", 4, tx, { renewal: { gracePeriodExpiresDate: grace }, renewalSigner: rogue });
  res = await note(notification({ type: "DID_FAIL_TO_RENEW", uuid: "n-g4", signedTransactionInfo: await chain.sign(tx) }));
  assertEquals([res.status, got().length], [502, before], "unsigned renewal info grants nothing and is no push");
  // Then the grace expires into billing retry (status 3), which holds nothing; a revoked one in grace holds nothing either.
  hold("2000000000000070", 4, tx, { renewal: { gracePeriodExpiresDate: grace } });
  await note(notification({ type: "DID_FAIL_TO_RENEW", uuid: "n-g5", signedTransactionInfo: await chain.sign(tx) }));
  assertEquals(got().at(-1)!.active, true);
  hold("2000000000000070", 3, tx);
  await note(notification({ type: "GRACE_PERIOD_EXPIRED", uuid: "n-g6", signedTransactionInfo: await chain.sign(tx) }));
  assertEquals(got().at(-1)!.active, false);
  hold("2000000000000070", 4, { ...tx, revocationDate: Date.now() - 1000 }, { renewal: { gracePeriodExpiresDate: grace } });
  await note(notification({ type: "REVOKE", uuid: "n-g7", signedTransactionInfo: await chain.sign(tx) }));
  assertEquals(got().at(-1)!.active, false);
  // A claim in the grace is refused as expired (the player's own device sends a current transaction, which a renewal replaces).
  res = await claim(tx);
  assertEquals([res.status, (await res.json()).error], [409, "expired"]);
  assertEquals(apple.calls.length > 0, true);
});

Deno.test("grace is held through the plan's merge and in the read of Apple, and only to its end", () => {
  const app = { bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "analysis" }, sandbox: false };
  const at = Date.now();
  const tx = (over: object) => ({
    transactionId: "t", originalTransactionId: "o", bundleId: BUNDLE, environment: "Production", productId: PREMIUM, appAccountToken: ANA,
    expiresDate: at - DAY, revocationDate: null, status: 4, graceUntil: at + 2 * DAY, ...over,
  }) as Parameters<typeof heldOf>[0][number];
  assertEquals(heldOf([tx({})], app, ANA, "analysis", at), { active: true, through: Math.floor((at + 2 * DAY) / 1000) });
  for (const [why, over] of [["no grace end", { graceUntil: null }], ["grace ended", { graceUntil: at - 1 }], ["revoked", { revocationDate: at - 2 }], ["billing retry", { status: 3 }]] as const) {
    assertEquals([why, heldOf([tx(over)], app, ANA, "analysis", at)], [why, { active: false, through: 0 }]);
  }
});

Deno.test("a sandbox app is served only by a broker that holds its tenant in the sandbox", () => {
  const app = (sandbox: boolean, tenant = A) => ({ apps: [{ bundleId: BUNDLE, tenant, products: { [PREMIUM]: "analysis" }, sandbox }] });
  const issuer = "https://broker.example", a = "^https://a\\.example$";
  checkSandboxApps(app(false), { issuer, hasSandbox: false }); // a live app, on any broker
  checkSandboxApps(app(true), { issuer, sandboxTenants: a, hasSandbox: true }); // a sandboxed tenant's, on a broker with a sandbox
  // A pattern that matches the tenant, one that does not, and none; without a sandbox broker (a pattern alone serves its tenants live) none may pass.
  for (const [sandboxTenants, hasSandbox] of [[undefined, false], [undefined, true], ["^https://b\\.example$", true], [a, false]] as const) {
    try {
      checkSandboxApps(app(true), { issuer, sandboxTenants, hasSandbox });
    } catch (e) {
      assertEquals(/has sandbox: true/.test((e as Error).message), true);
      assertEquals(/is not one BILLING_SANDBOX_TENANTS holds/.test((e as Error).message), sandboxTenants !== a, `${sandboxTenants} ${hasSandbox}`);
      continue;
    }
    throw new Error(`a sandbox app on a live tenant was accepted (${sandboxTenants}, sandbox broker ${hasSandbox})`);
  }
  // A matching pattern with no sandbox broker names what is missing, not the pattern.
  try {
    checkSandboxApps(app(true), { issuer, sandboxTenants: a, hasSandbox: false });
  } catch (e) {
    assertEquals(/matches its tenant https:\/\/a\.example, but no sandbox broker starts.*STRIPE_SANDBOX_SECRET_KEY/.test((e as Error).message), true);
  }
});

// main.ts started as a process, so what it passes the check as hasSandbox and underTest is tested, not only the check. Each exits before it
// listens: the process may reach no host but the machine's own, the Stripe and App Store values are made up, and it is killed after 10 s.
Deno.test("main.ts refuses a sandbox app with no sandbox broker, and gets past the check with one", async () => {
  const apps = JSON.stringify([{ bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "analysis" }, sandbox: true }]);
  const start = async (more: Record<string, string | undefined>) => {
    const env: Record<string, string> = {
      HOME: Deno.env.get("HOME") ?? "/", PORT: "0", BROKER_ISSUER: "https://broker.invalid", BROKER_SECRET: "s".repeat(32),
      APPSTORE_APPS: apps, APPSTORE_ROOTS: chain.rootPem, APPSTORE_ISSUER_ID: "i", APPSTORE_KEY_ID: "k", APPSTORE_KEY: key,
      STRIPE_SECRET_KEY: "sk_test_made_up", STRIPE_WEBHOOK_SECRET: "whsec_made_up", BILLING_SANDBOX_TENANTS: "^https://a\\.example$",
    };
    for (const [k, v] of Object.entries(more)) if (v === undefined) delete env[k]; else env[k] = v;
    const out = await new Deno.Command(Deno.execPath(), {
      args: ["run", "--no-config", "--no-prompt", "--allow-env", "--allow-read", "--allow-net=127.0.0.1", new URL("./main.ts", import.meta.url).pathname],
      clearEnv: true, stdout: "null", stderr: "piped", env, signal: AbortSignal.timeout(10_000),
    }).output();
    const said = new TextDecoder().decode(out.stderr);
    if (/Listening on/.test(said)) throw new Error(`the broker listened: ${said}`);
    return { code: out.code, said };
  };
  const refused = (r: { code: number; said: string }) => r.code !== 0 && /has sandbox: true/.test(r.said);
  const webhook = (r: { code: number; said: string }) => r.code !== 0 && !/has sandbox: true/.test(r.said) && /needs STRIPE_SANDBOX_WEBHOOK_SECRET/.test(r.said);
  const none = await start({});
  assertEquals(refused(none), true, none.said);
  const keyed = await start({ STRIPE_SANDBOX_SECRET_KEY: "sk_test_made_up_sandbox" });
  assertEquals(webhook(keyed), true, keyed.said);
  // Through the door with the sandbox's tenants is a sandbox too, though no sandbox key is set.
  const door = await start({ STRIPE_SECRET_KEY: undefined, STRIPE_DOOR: "http://127.0.0.1:1" });
  assertEquals(webhook(door), true, door.said);
  // A localhost issuer is checked unless the harness says it is a test.
  const local = await start({ BROKER_ISSUER: "http://localhost:28463" });
  assertEquals(refused(local), true, local.said);
  // The stand-in (localhost, no key, no webhook secret) starts no sandbox whatever the sandbox key says.
  const standIn = await start({ BROKER_ISSUER: "http://localhost:28463", STRIPE_SECRET_KEY: undefined, STRIPE_WEBHOOK_SECRET: undefined, STRIPE_SANDBOX_SECRET_KEY: "sk_test_made_up_sandbox" });
  assertEquals(refused(standIn), true, standIn.said);
});

Deno.test("the check is skipped only for a localhost issuer under the test harness", () => {
  const live = { apps: [{ bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "analysis" }, sandbox: true }] };
  const skipped = (issuer: string, underTest?: string) => {
    try {
      checkSandboxApps(live, { issuer, sandboxTenants: "^https://a\\.example$", hasSandbox: false, underTest });
      return true;
    } catch {
      return false;
    }
  };
  assertEquals(skipped("http://localhost:28463"), false, "a localhost issuer alone is checked");
  assertEquals(skipped("http://localhost:28463", "1"), true);
  assertEquals(skipped("http://localhost/", "1"), true);
  for (const underTest of ["true", "0", ""]) assertEquals(skipped("http://localhost:28463", underTest), false, `BILLING_UNDER_TEST=${underTest}`);
  for (const issuer of ["https://broker.example", "https://localhost.evil.example", "http://127.0.0.1:1"]) assertEquals(skipped(issuer, "1"), false, `${issuer} is checked though the variable is set`);
});

// Each link of the chain is verified here with WebCrypto, not by the runtime's X509Certificate (deno 2.5.0, the broker image's, lacks its verify).
Deno.test("a certificate altered after its issuer signed it, or signed with an algorithm that is not ECDSA with SHA-2, is refused", async () => {
  const payload = { transactionId: "1" };
  const now = Date.now() + 10_000;
  const bytes = (b64: string) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
  const text = (u: Uint8Array) => btoa(String.fromCharCode(...u));
  // A byte of tbsCertificate changed (the last letter of the subject's name): the issuer's signature no longer holds.
  const tamper = (b64: string, name: string) => {
    const der = bytes(b64), needle = new TextEncoder().encode(name);
    const at = der.findIndex((_, i) => needle.every((x, j) => der[i + j] === x));
    if (at < 0) throw new Error("fixture: name not found");
    der[at + needle.length - 1] ^= 1;
    return text(der);
  };
  const refuses = async (x5c: string[], why: string) => {
    try {
      await verifySigned(await chain.sign(payload, { x5c }), [chain.rootPem], now);
    } catch (e) {
      assertEquals((e as Error).message, `signed data refused: ${why}`);
      return;
    }
    throw new Error(`${why}: accepted`);
  };
  const [leaf, inter, root] = chain.x5c;
  assertEquals(await verifySigned(await chain.sign(payload, { x5c: [leaf, inter, root] }), [chain.rootPem], now), payload);
  await refuses([tamper(leaf, "Test leaf"), inter, root], "certificate chain");
  await refuses([leaf, tamper(inter, "Test inter"), root], "certificate chain");
  // A root that is not the pinned one is refused too, whatever it says of itself.
  await refuses([leaf, inter, tamper(root, "Test Root CA")], "not Apple's root");
  // A signature algorithm other than ecdsa-with-SHA256/384 (here: the OID of ecdsa-with-SHA512 in place of SHA-256, in both
  // the certificate's signatureAlgorithm and tbsCertificate's signature): refused, never verified under a hash it did not name.
  const sha256 = [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02];
  const to512 = (b64: string) => {
    const der = bytes(b64);
    for (let i = 0; i + 8 <= der.length; i++) if (sha256.every((x, j) => der[i + j] === x)) der[i + 7] = 0x04;
    return text(der);
  };
  await refuses([to512(leaf), inter, root], "certificate chain");
  // A chain that is not DER at all.
  await refuses([leaf, text(new Uint8Array(40)), root], "certificate chain");
});

Deno.test("Apple's own shape: a P-384 root and intermediate signing with SHA-384 verify, under a P-256 leaf", async () => {
  const apple = await makeChain({ p384: true });
  const payload = { transactionId: "1" };
  assertEquals(await verifySigned(await apple.sign(payload), [apple.rootPem], Date.now() + 10_000), payload);
  // Not under another chain's root, whatever its curve.
  try {
    await verifySigned(await apple.sign(payload), [chain.rootPem], Date.now() + 10_000);
  } catch (e) {
    assertEquals((e as Error).message, "signed data refused: not Apple's root");
    return;
  }
  throw new Error("accepted under another root");
});

// Apple's notification names no tenant; the broker in two modes chose the live one for every one of them (PRONTO-1854), so a
// sandbox tenant's notification was read against the live Stripe account. The bundle's tenant, from the configuration, chooses.
Deno.test("two tenants' notifications go to the mode their bundle's tenant sells in, whatever came before", async () => {
  const { config } = await setup({ sandbox: true });
  const seen: string[] = [];
  const mode = (name: string) => async (req: Request) => { seen.push(name); await req.body?.cancel(); return new Response(name); };
  const handler = twoModes({
    live: mode("live"), sandbox: mode("sandbox"), sandboxed: (t) => t === A, sandboxWebhookSecret: "whsec_sandbox", appstore: true, appstoreConfig: config,
  });
  const note = async (bundleId: string, signer: Chain = chain) =>
    await (await handler(new Request(`${ISSUER}/appstore`, { method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ signedPayload: await signer.sign(notification({ type: "DID_RENEW", uuid: "n", bundleId, environment: bundleId === BUNDLE ? "Sandbox" : "Production" })) }) }))).text();
  // Sandbox tenant A, live tenant B, alternating: each goes where its own bundle's tenant sells, never where the last one went.
  assertEquals(await note(BUNDLE), "sandbox", "tenant A's bundle");
  assertEquals(await note(OTHER_BUNDLE), "live", "tenant B's bundle");
  assertEquals(await note(OTHER_BUNDLE), "live");
  assertEquals(await note(BUNDLE), "sandbox");
  // A bundle the operator holds for no tenant, a signature that is Apple's or not: the live broker, which refuses what it does not hold.
  assertEquals(await note("com.example.unknown"), "live");
  assertEquals(await note(BUNDLE, rogue), "sandbox", "routing believes nothing; the mode chosen refuses the signature");
  for (const body of ["not json", "{}", JSON.stringify({ signedPayload: "a" }), JSON.stringify({ signedPayload: "a.b.c" }), JSON.stringify({ signedPayload: 7 })]) {
    assertEquals(await (await handler(new Request(`${ISSUER}/appstore`, { method: "POST", body }))).text(), "live", body);
  }
  assertEquals(seen.length, 11, "each notification reached exactly one mode");
});

// DER, as far as the tests below cut a certificate and put it together again.
const span = (b: Uint8Array, at: number) => {
  const n = b[at + 1] & 0x80 ? b[at + 1] & 0x7f : 0;
  let len = n ? 0 : b[at + 1];
  for (let i = 0; i < n; i++) len = len * 256 + b[at + 2 + i];
  return { at, tag: b[at], start: at + 2 + n, end: at + 2 + n + len };
};
const kids = (b: Uint8Array, e: { start: number; end: number }) => {
  const out = [];
  for (let at = e.start; at < e.end;) out.push(span(b, at)), at = out.at(-1)!.end;
  return out;
};
const cat = (...p: ArrayLike<number>[]) => Uint8Array.from(p.flatMap((x) => Array.from(x)));
const der = (tag: number, body: Uint8Array) => cat(body.length < 128 ? [tag, body.length] : body.length < 256 ? [tag, 0x81, body.length] : [tag, 0x82, body.length >> 8, body.length & 255], body);

// Stricter parsing (PRONTO-1859): what the DER readers took that DER does not allow. None of it forged a purchase (the signatures
// still had to verify); each is refused now the way the file refuses any other malformed input.
Deno.test("a certificate's outer tag must be SEQUENCE", async () => {
  const payload = { transactionId: "1" };
  const now = Date.now() + 10_000;
  const [leaf, inter, root] = chain.x5c;
  // The first byte is outside what the issuer signed, so every signature in the chain still holds.
  const retag = (b64: string, tag: number) => {
    const der = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
    der[0] = tag;
    return btoa(String.fromCharCode(...der));
  };
  assertEquals(await verifySigned(await chain.sign(payload, { x5c: [leaf, inter, root] }), [chain.rootPem], now), payload);
  for (const tag of [0x31, 0x02, 0x00, 0x10]) {
    for (const x5c of [[retag(leaf, tag), inter, root], [leaf, retag(inter, tag), root]]) {
      try {
        await verifySigned(await chain.sign(payload, { x5c }), [chain.rootPem], now);
      } catch (e) {
        assertEquals((e as Error).message, "signed data refused: certificate chain");
        continue;
      }
      throw new Error(`tag ${tag}: accepted`);
    }
  }
  // A pinned root with the wrong tag is no root: it fails when the operator sets it, and anchors nothing before.
  const pinned = (tag: number) => `-----BEGIN CERTIFICATE-----\n${retag(root, tag)}\n-----END CERTIFICATE-----\n`;
  try {
    await verifySigned(await chain.sign(payload), [pinned(0x31)], now);
    throw new Error("a root with the wrong tag anchored the chain");
  } catch (e) {
    assertEquals((e as Error).message, "signed data refused: not Apple's root");
  }
});

Deno.test("a certificate's validity dates must be real dates", async () => {
  const env = (o: Record<string, string>) => (k: string) => o[k];
  const apps = JSON.stringify([{ bundleId: BUNDLE, tenant: A, products: { [PREMIUM]: "analysis" } }]);
  // The pinned root with its validity set to the two times given (UTCTime YYMMDDHHMMSSZ, or GeneralizedTime YYYYMMDDHHMMSSZ when
  // 15 characters): the configuration reads the dates but does not check the signature, which these do not touch.
  const rootWith = (before: string, after: string) => {
    const b = Uint8Array.from(atob(chain.x5c[2]), (c) => c.charCodeAt(0));
    const top = span(b, 0), tbs = span(b, top.start);
    const fields = kids(b, tbs);
    const v = fields[fields[0].tag === 0xa0 ? 4 : 3];
    const time = (t: string) => der(t.length === 15 ? 0x18 : 0x17, new TextEncoder().encode(t));
    const body = cat(b.slice(tbs.start, v.at), der(0x30, cat(time(before), time(after))), b.slice(v.end, tbs.end));
    return `-----BEGIN CERTIFICATE-----\n${btoa(String.fromCharCode(...der(0x30, cat(der(0x30, body), b.slice(tbs.end)))))}\n-----END CERTIFICATE-----\n`;
  };
  const read = (before: string, after: string) =>
    appstoreConfigFrom(env({ APPSTORE_APPS: apps, APPSTORE_ROOTS: rootWith(before, after), APPSTORE_ISSUER_ID: "i", APPSTORE_KEY_ID: "k", APPSTORE_KEY: key }));
  // Real dates: a leap day in a leap year, the last second of a day and of a year, and the last day of each month, in a common year
  // and in a leap one, in either kind of time (GeneralizedTime from 2050 on, and for 2000 and 2100 as a century year).
  const last = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  const mm = (m: number) => String(m + 1).padStart(2, "0");
  const real = ["280229235959Z", "261231235959Z", "260430235959Z", "261231000000Z", "20500831235959Z", "20000229000000Z"];
  const carried = ["261332000000Z", "270229000000Z", "261131000000Z", "260431000000Z", "260230000000Z", "260100000000Z", "260001000000Z", "261231240000Z", "261231236000Z", "261231235960Z", "21000229000000Z", "20500832000000Z"];
  for (const [m, days] of last.entries()) {
    real.push(`27${mm(m)}${days}235959Z`, `28${mm(m)}${m === 1 ? 29 : days}235959Z`);
    carried.push(`27${mm(m)}${days + 1}000000Z`, `28${mm(m)}${(m === 1 ? 29 : days) + 1}000000Z`);
  }
  for (const after of real) assertEquals((await read("260101000000Z", after))!.roots.length, 1, after);
  // Dates that do not exist, which Date.UTC would carry into the next month or day: refused, in either field.
  for (const bad of carried) {
    for (const [before, after] of [[bad, "261231235959Z"], ["260101000000Z", bad]]) {
      try {
        await read(before, after);
      } catch (e) {
        assertEquals((e as Error).message, "der");
        continue;
      }
      throw new Error(`${bad}: accepted`);
    }
  }
});

Deno.test("an ECDSA signature is a SEQUENCE of two INTEGERs in their shortest form, never negative", () => {
  const hex = (s: string) => Uint8Array.from(s.match(/../g) ?? [], (b) => parseInt(b, 16));
  const out = (u: Uint8Array) => Array.from(u, (b) => b.toString(16).padStart(2, "0")).join("");
  // n is 4 here, a curve of four bytes: the cases are the shapes a signature of 32 or 48 takes.
  const cases: [string, string, string | null][] = [
    ["r and s as long as the curve", "300c02047f00000102047e000002", "7f0000017e000002"],
    ["r and s shorter than the curve", "300702010102020a0b", "0000000100000a0b"],
    ["r and s needing their leading zero byte", "300b02050080000001020200ff", "80000001000000ff"],
    ["zero, as one byte", "3006020100020101", "0000000000000001"],
    ["a SET, not a SEQUENCE", "310c02047f00000102047e000002", null],
    ["an INTEGER's tag as the outer one", "020c02047f00000102047e000002", null],
    ["the SEQUENCE's low five bits only", "100c02047f00000102047e000002", null],
    ["bytes after the SEQUENCE", "300c02047f00000102047e00000200", null],
    ["r with a zero byte it does not need", "300d0205007f00000102047e000002", null],
    ["s with a zero byte it does not need", "300d02047f0000010205007e000002", null],
    ["r with two zero bytes", "300a02050000800001020101", null],
    ["r of zeros only, longer than one byte", "300702020000020101", null],
    ["a negative r", "300c02048000000102047e000002", null],
    ["a negative s", "300c02047f000001020480000002", null],
    ["a single negative byte", "3006020180020101", null],
    ["an INTEGER with no content", "30050200020101", null],
    ["r wider than the curve", "300a02050100000001020101", null],
  ];
  for (const [why, der, raw] of cases) {
    if (raw !== null) {
      assertEquals(out(rawSignature(hex(der), 4)), raw, why);
      continue;
    }
    try {
      rawSignature(hex(der), 4);
    } catch (e) {
      assertEquals((e as Error).message, "der", why);
      continue;
    }
    throw new Error(`${why}: accepted`);
  }
});

Deno.test("a certificate's signature is read as strictly as any other DER", async () => {
  const payload = { transactionId: "1" };
  const now = Date.now() + 10_000;
  const bytes = (b64: string) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
  // A certificate with its signatureValue replaced: outside what the issuer signed, so only how it is read can refuse it.
  const resign = (b64: string, change: (sig: Uint8Array) => Uint8Array) => {
    const b = bytes(b64), top = span(b, 0), tbs = span(b, top.start), alg = span(b, tbs.end), sig = span(b, alg.end);
    return btoa(String.fromCharCode(...der(0x30, cat(b.slice(top.start, alg.end), der(0x03, cat([0], change(b.slice(sig.start + 1, sig.end))))))));
  };
  const ints = (sig: Uint8Array) => {
    const [r, s] = kids(sig, span(sig, 0));
    return [sig.slice(r.start, r.end), sig.slice(s.start, s.end)];
  };
  const variants: Record<string, (sig: Uint8Array) => Uint8Array> = {
    "a SET": (sig) => cat([0x31], sig.slice(1)),
    "r with a zero byte it does not need": (sig) => {
      const [r, s] = ints(sig);
      return der(0x30, cat(der(0x02, cat([0], r)), der(0x02, s)));
    },
    "bytes after the SEQUENCE": (sig) => cat(sig, [0, 0]),
  };
  const [leaf, inter, root] = chain.x5c;
  const accepts = async (x5c: string[]) => assertEquals(await verifySigned(await chain.sign(payload, { x5c }), [chain.rootPem], now), payload);
  await accepts([resign(leaf, (sig) => sig), resign(inter, (sig) => sig), root]);
  for (const [why, change] of Object.entries(variants)) {
    for (const x5c of [[resign(leaf, change), inter, root], [leaf, resign(inter, change), root]]) {
      try {
        await verifySigned(await chain.sign(payload, { x5c }), [chain.rootPem], now);
      } catch (e) {
        assertEquals((e as Error).message, "signed data refused: certificate chain", why);
        continue;
      }
      throw new Error(`${why}: accepted`);
    }
  }
});
