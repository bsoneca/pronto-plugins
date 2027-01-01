// The billing broker: one service the operator runs for every application,
// in front of the one Stripe platform account the operator holds. An
// application sells subscriptions through it with no Stripe account, key or
// dashboard of its own; its author is paid out through a Stripe connected
// account the broker opens for the application's origin (core.ts says how
// tenants stay apart).
//
// It keeps nothing of its own: which origin a connected account pays, which
// tenant and account a customer and a subscription are, all ride Stripe's
// metadata, and a tenant's plans are read from its origin. A webhook is
// answered only once the tenant has taken the entitlement it carries, so
// Stripe's own retries redeliver what a tenant missed.
//
// Plain HTTP: TLS is the platform's. BROKER_SECRET derives the manage
// tokens; BILLING_SIGNING_KEY is the key entitlements are signed with, kept
// because a tenant checks a token it receives against the key it was told
// of. One instance: an entitlement's `ver` is this process's clock.
import { base64url, clientAddress, esc, tunnelAddressOn, type Jwk, json, page, randomToken, signEs256 } from "../shared.ts";
import {
  accountOf, chargesAt, checkoutSession, type Consent, consentChecked, readCapped, derivedKey, entitlementClaims, entitlementOf,
  firstChargeFailed, lookupKeyOf, manageTokenOf, ownerOf, parsePublished, type Plan, type Published, returnTo, same, type Subscription,
  tenantOf, trialOf, trialSpent,
} from "./core.ts";
import { bodyLimitOf, endpointRefusal, type Routed, type Stripe, StripeError, transportUsed, webhookSigned, withCappedBody } from "./stripe.ts";
import { MemoryStore, type Store } from "./store.ts";
import { appOf, tenantOfNotification, AppStoreRefused, type AppStoreConfig, appstoreConfigFrom, checkSandboxApps, appstore, merged, transactionOf, verifySigned } from "./appstore.ts";
import { RULES } from "../rules.ts";

/** Where a tenant publishes its owner and its plans. */
export const PUBLISHED_PATH = "/.well-known/pronto-billing.json";
/** Where a tenant takes the entitlements the broker pushes. */
export const EVENTS_PATH = "/billing/events";
/** Where a tenant gives back what an account consented to, for a ticket it minted. */
export const CONSENT_PATH = "/billing/trial/consent";

// How long a delivered Stripe event is known: past Stripe's three days of sending it again.
// One source for the webhook's retention and lease (rules.cue).
const EVENT_KEPT_MS = RULES.claimRetentionMs;
// How long one replica holds a Stripe event while it works on it, and short enough that a pod that died
// with one leaves the event to Stripe's next send. Work inside is bounded below it: each call to Stripe
// or the door waits 15 s a try, a push 10 s, and no round starts after a quarter of the lease, so a
// round in an ordinary outage ends before the lease does; a stalled one that outlives it is at worst
// pushed by a second replica too, which the tenant takes as one entitlement newer than the other.
const EVENT_LEASE_MS = RULES.claimLeaseMs;

/** A tenant as the mode test takes it: without a trailing slash. */
const unslashed = (t: string) => t.replace(/\/$/, "");

export const SUBSCRIPTION_EVENTS = new Set([
  "customer.subscription.created", "customer.subscription.updated", "customer.subscription.deleted",
  "customer.subscription.paused", "customer.subscription.resumed",
]);

/** A connected account as /v2/core/accounts has it, its recipient configuration included. */
interface Account {
  id: string;
  metadata?: Record<string, string>;
  configuration?: { recipient?: { capabilities?: { stripe_balance?: { stripe_transfers?: { status?: string } } } } };
}
const RECIPIENT = { include: ["configuration.recipient"] };
/** Whether an account takes the transfers a tenant's payments make to it: its payouts are set up. */
export const payable = (a: Account | null): a is Account => a?.configuration?.recipient?.capabilities?.stripe_balance?.stripe_transfers?.status === "active";
/** How an author sets up payouts again, from their own terminal. */
const ONBOARD = "deno run billing/owner.ts onboard";

/** The signing key from its JWK, or one minted for this run when there is none. */
export async function signingKey(jwk?: string): Promise<{ key: CryptoKey; publicJwk: Jwk }> {
  if (!jwk) {
    const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
    const kid = randomToken(8);
    return { key: pair.privateKey, publicJwk: { ...(await crypto.subtle.exportKey("jwk", pair.publicKey)), kid, alg: "ES256", use: "sig" } };
  }
  const priv = JSON.parse(jwk) as Jwk;
  if (priv.kty !== "EC" || priv.crv !== "P-256" || !priv.d || !priv.kid) throw new Error("BILLING_SIGNING_KEY is a P-256 private JWK with a kid");
  const key = await crypto.subtle.importKey("jwk", priv, { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  return { key, publicJwk: { kty: "EC", crv: "P-256", x: priv.x, y: priv.y, kid: priv.kid, alg: "ES256", use: "sig" } };
}

/** A new signing key, as BILLING_SIGNING_KEY holds it. */
export async function newSigningKey(): Promise<string> {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
  return JSON.stringify({ ...(await crypto.subtle.exportKey("jwk", pair.privateKey)), kid: base64url(crypto.getRandomValues(new Uint8Array(6))) });
}

async function body(req: Request): Promise<Record<string, unknown>> {
  const text = await readCapped(req.body, RULES.bodyLimits.request, req.headers.get("content-length"));
  if (text === null) return {};
  if ((req.headers.get("content-type") ?? "").startsWith("application/json")) {
    try {
      const v = JSON.parse(text);
      return typeof v === "object" && v !== null ? v : {};
    } catch {
      return {};
    }
  }
  return Object.fromEntries(new URLSearchParams(text));
}

export async function broker(p: {
  issuer: string;
  secret: string;
  stripe: Stripe;
  webhookSecret: string;
  signingKey?: string;
  /** The share of each payment the platform keeps, in percent. */
  feePercent?: number;
  /** How the broker reaches tenants: their published plans, and their events. */
  fetcher?: typeof fetch;
  cacheMs?: number;
  /** What every replica shares (store.ts): this process's memory unless the broker has a database. */
  store?: Store;
  /** Which Stripe account this broker answers for: the live broker and its sandbox share one store, so the
   * per-client limits are kept apart by it. */
  mode?: "live" | "sandbox";
  /** Given where two modes run side by side: whether a tenant sells in the sandbox. A Stripe notice
   * changes only the plan of a tenant that sells in the mode it came from. Without it, one mode serves every notice. */
  sandboxed?: (tenant: string) => boolean;
  /** Whether this broker is asked which way each call goes (STRIPE_DOOR_ASKED). Only then does it have a /route: a
   * fixed-route broker has none. */
  doorAsked?: boolean;
  /** The App Store as a second source of entitlements (appstore.ts): off, and its routes 404, unless given. */
  appstore?: AppStoreConfig;
  /** Whether the client address is the `cf-connecting-ip` of the node's tunnel (BILLING_TUNNEL_ADDRESS, set by metal.nu). */
  tunnelAddress?: boolean;
}) {
  const issuer = p.issuer.replace(/\/$/, "");
  // A broker on a developer's machine serves tenants there too.
  const local = /^https?:\/\/localhost(:\d+)?$/.test(issuer);
  const tenant = (v: unknown) => tenantOf(v, local);
  const manageKey = await derivedKey(p.secret, "billing manage");
  const signing = await signingKey(p.signingKey);
  const fetcher = p.fetcher ?? fetch;
  const cacheMs = p.cacheMs ?? 300_000;
  const fee = p.feePercent ?? 0;
  if (!(fee >= 0 && fee < 100)) throw new Error("the fee is a percentage under 100");
  const store = p.store ?? new MemoryStore();
  // What a caller nobody signed in may make the broker ask of Stripe, counted over every replica.
  const perTenant = (t: string) => store.take("tenant", t, 120, 60_000);
  const mode = p.mode ?? "live";
  // The anonymous route probe has limiters of its own: it never spends a player's checkout, trial or probe quota.
  const routeClient = (c: string) => store.take(`route client ${mode}`, c, RULES.routeLimits.perClient, RULES.routeLimits.windowMs);
  const routeAll = () => store.take(`route all ${mode}`, "all", RULES.routeLimits.global, RULES.routeLimits.windowMs);
  // Calls a minute for each client address, over every tenant that calls from it: 60 where the address is the
  // tunnel's, 20 otherwise.
  const perClient = (c: string) => store.take(`client ${mode}`, c, p.tunnelAddress ? 60 : 20, 60_000);
  // A trial route's own, taken before a ticket is tried, which a junk one must not spend the tenant's bucket on: 180 a
  // minute where the address is the tunnel's, 60 otherwise.
  const trialClient = (c: string) => store.take(`trial client ${mode}`, c, p.tunnelAddress ? 180 : 60, 60_000);
  // Each entitlement newer than every one before it, from any replica, though two are signed in one
  // millisecond.
  const nextVer = () => store.tick("ver", Date.now());

  // A tenant's published plans, for a few minutes.
  const published = new Map<string, { at: number; doc: Published }>();
  async function publishedBy(t: string, fresh = false): Promise<{ ok: true; doc: Published } | { ok: false; error: string }> {
    const held = published.get(t);
    if (!fresh && held && Date.now() - held.at < cacheMs) return { ok: true, doc: held.doc };
    let res: Response;
    try {
      res = await fetcher(`${t}${PUBLISHED_PATH}`, { redirect: "manual", signal: AbortSignal.timeout(10_000) });
    } catch {
      return { ok: false, error: `${t}${PUBLISHED_PATH} unreachable` };
    }
    if (res.status !== 200) {
      await res.body?.cancel();
      return { ok: false, error: `${t}${PUBLISHED_PATH} answered ${res.status}` };
    }
    const text = await readCapped(res.body, 16_384, res.headers.get("content-length"));
    if (text === null) return { ok: false, error: `${t}${PUBLISHED_PATH} is over 16 KB` };
    let parsed;
    try {
      parsed = parsePublished(JSON.parse(text));
    } catch {
      return { ok: false, error: `${t}${PUBLISHED_PATH} is not JSON` };
    }
    if (!parsed.ok) return { ok: false, error: `${t}${PUBLISHED_PATH}: ${parsed.error}` };
    published.set(t, { at: Date.now(), doc: parsed.published });
    return { ok: true, doc: parsed.published };
  }

  // The connected account that pays a tenant's author, found by its metadata;
  // a tenant without one is not looked for again for a minute, by any replica, until its author
  // onboards through one of them.
  const accounts = new Map<string, string>();
  async function connectedAccount(t: string): Promise<Account | null> {
    const id = accounts.get(t);
    if (id) return await p.stripe<Account>("GET", `/v2/core/accounts/${id}`, RECIPIENT);
    if (await store.seen("no account", t)) return null;
    // Twenty at most to a page, as /v2 lists are; a listed account leaves its
    // configurations out, so the one found is read again.
    let page: string | null = null;
    for (;;) {
      const got: { data: Account[]; next_page_url?: string | null } = await p.stripe("GET", "/v2/core/accounts", {
        limit: 20, applied_configurations: ["recipient"], ...(page ? { page } : {}),
      });
      const found = got.data.find((a) => a.metadata?.tenant === t);
      if (found) {
        accounts.set(t, found.id);
        return await p.stripe<Account>("GET", `/v2/core/accounts/${found.id}`, RECIPIENT);
      }
      page = got.next_page_url ? new URL(got.next_page_url, "https://api.stripe.com").searchParams.get("page") : null;
      if (!page || got.data.length === 0) {
        await store.remember("no account", t, 60_000);
        return null;
      }
    }
  }

  // Every customer one account of one tenant is: Stripe's search lags a
  // creation by up to a minute, so the one just made is named beside it.
  async function customersOf(t: string, account: string, known?: string): Promise<string[]> {
    const found = await p.stripe<{ data: { id: string }[] }>("GET", "/v1/customers/search", {
      query: `metadata['tenant']:'${t}' AND metadata['account']:'${account}'`, limit: 10,
    });
    return [...new Set([...(known ? [known] : []), ...found.data.map((c) => c.id)])];
  }

  async function subscriptionsOf(customers: string[]): Promise<Subscription[]> {
    const all: Subscription[] = [];
    for (const customer of customers) {
      all.push(...(await p.stripe<{ data: Subscription[] }>("GET", "/v1/subscriptions", { customer, status: "all", limit: 100 })).data);
    }
    return all;
  }

  async function priceOf(t: string, planId: string, plan: Plan): Promise<string> {
    const key = await lookupKeyOf(t, planId, plan);
    const found = await p.stripe<{ data: { id: string }[] }>("GET", "/v1/prices", { lookup_keys: [key], active: true, limit: 1 });
    if (found.data[0]) return found.data[0].id;
    const [[currency, amount], ...others] = Object.entries(plan.prices);
    const price = await p.stripe<{ id: string }>("POST", "/v1/prices", {
      currency, unit_amount: amount, recurring: { interval: plan.interval }, lookup_key: key, transfer_lookup_key: true,
      ...(others.length ? { currency_options: Object.fromEntries(others.map(([c, a]) => [c, { unit_amount: a }])) } : {}),
      product_data: { name: `${plan.name} · ${new URL(t).host}`, metadata: { tenant: t, plan: planId } },
      metadata: { tenant: t, plan: planId },
    });
    return price.id;
  }

  const apps = p.appstore ? appstore({ config: p.appstore, store, fetcher }) : undefined;

  // The entitlement of one account to one plan, read from Stripe and signed for its tenant. What the App Store
  // last said the account holds counts beside it, so a Stripe event never lapses a plan Apple still holds.
  async function entitlement(t: string, account: string, plan: string, known?: string) {
    const ver = await nextVer();
    const subs = await subscriptionsOf(await customersOf(t, account, known));
    const held = merged(entitlementOf(subs, t, account, plan), (await apps?.heldBy(t, account, plan)) ?? null);
    const token = await signEs256(signing.key, signing.publicJwk.kid!, entitlementClaims({
      issuer, tenant: t, account, plan, ...held, manage: await manageTokenOf(manageKey, t, account), ver, trial: trialOf(subs, t, account, plan),
    }));
    return { held, token };
  }

  /** Pushes an entitlement to its tenant: whether it was taken, whether it never
   * will be (a refusal of the tenant's own, not an outage), and whether the tenant is gone
   * (its events address answered 404 or 410: no such service any more). */
  async function push(t: string, token: string): Promise<{ taken: boolean; refused: boolean; gone: boolean; why: string }> {
    try {
      const res = await fetcher(`${t}${EVENTS_PATH}`, {
        method: "POST", headers: { "content-type": "application/jwt" }, body: token, redirect: "manual", signal: AbortSignal.timeout(10_000),
      });
      await res.body?.cancel();
      return { taken: res.ok, refused: res.status >= 400 && res.status < 500 && res.status !== 408 && res.status !== 429, gone: res.status === 404 || res.status === 410, why: `answered ${res.status}` };
    } catch {
      return { taken: false, refused: false, gone: false, why: "unreachable" };
    }
  }

  // An author sets up payouts with the secret whose hash the origin
  // publishes: from their own terminal (billing/owner.ts onboard),
  // so the secret is never in a link. An account already set up is managed at
  // Stripe, never through the broker.
  async function onboard(req: Request): Promise<Response> {
    const b = await body(req);
    const t = tenant(b.tenant);
    if (!t || typeof b.owner !== "string" || b.owner.length < 32) return json(400, { error: "tenant and owner required" });
    const doc = await publishedBy(t, true);
    if (!doc.ok) return json(409, { error: doc.error });
    if (!same(doc.doc.owner, await ownerOf(b.owner))) return json(403, { error: "owner refused" });
    let acct = await connectedAccount(t);
    if (payable(acct)) return json(409, { error: "payouts are set up: manage them at https://connect.stripe.com/express_login" });
    if (!acct) {
      // Stripe asks a recipient for a contact email, which the author gives as they set up
      // payouts: the origin publishes none.
      const email = typeof b.email === "string" && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(b.email) && b.email.length <= 254 ? b.email : null;
      if (!email) return json(400, { error: "email required: where Stripe reaches the author about payouts" });
      const platform = await p.stripe<{ country: string }>("GET", "/v1/account");
      const country = typeof b.country === "string" && /^[A-Z]{2}$/.test(b.country) ? b.country : platform.country;
      // A recipient of the transfers its tenant's payments make: the platform pays
      // Stripe's fees and answers for what the account owes. In the platform's own
      // country Stripe opens no recipient that could not also take card payments;
      // across a border it is a recipient alone.
      const home = country === platform.country;
      acct = await p.stripe<Account>("POST", "/v2/core/accounts", {
        dashboard: "express", contact_email: email, identity: { country: country.toLowerCase() }, metadata: { tenant: t },
        defaults: { profile: { business_url: t }, responsibilities: { fees_collector: "application", losses_collector: "application" } },
        configuration: {
          recipient: { capabilities: { stripe_balance: { stripe_transfers: { requested: true } } } },
          ...(home ? { merchant: { capabilities: { card_payments: { requested: true } } } } : {}),
        },
        ...RECIPIENT,
      }, `account ${t} ${country}`);
      accounts.set(t, acct.id);
      await store.forget("no account", t);
    }
    const done = `${issuer}/onboarded?tenant=${encodeURIComponent(t)}`;
    // Onboarding asks for what each configuration the account has needs: Stripe reads
    // them from the account, and takes no list of them on the link.
    const link = await p.stripe<{ url: string }>("POST", "/v2/core/account_links", {
      account: acct.id,
      use_case: { type: "account_onboarding", account_onboarding: { refresh_url: `${done}&expired=1`, return_url: done } },
    });
    return json(200, { url: link.url });
  }

  async function onboarded(url: URL): Promise<Response> {
    const t = tenant(url.searchParams.get("tenant"));
    if (!t) return page("Payouts", `<h1>This can't continue</h1>`, 400);
    const host = esc(new URL(t).host);
    if (url.searchParams.get("expired")) return page("Payouts", `<h1>That link expired</h1><p>Run <code>${ONBOARD}</code> for <span class="origin">${host}</span> again.</p>`);
    const acct = await connectedAccount(t);
    return payable(acct)
      ? page("Payouts set up", `<h1>Payouts for <span class="origin">${host}</span> are set up</h1><p>Manage them at <a href="https://connect.stripe.com/express_login">Stripe</a>.</p>`)
      : page("Payouts", `<h1>Payouts for <span class="origin">${host}</span> aren't set up yet</h1><p>Run <code>${ONBOARD}</code> again to finish.</p>`);
  }

  // The customer an account is at Stripe, made if it has none, with every subscription of it.
  async function customerOf(t: string, account: string): Promise<{ customer: string; subs: Subscription[] }> {
    const found = await customersOf(t, account);
    // Made at most once a day by this key, and found by search after.
    const customer = found[0] ?? (await p.stripe<{ id: string }>("POST", "/v1/customers", { metadata: { tenant: t, account } }, `customer ${t} ${account}`)).id;
    return { customer, subs: await subscriptionsOf([...new Set([customer, ...found])]) };
  }

  // One at a time for an account of a tenant, in any replica, so two requests do not both find no
  // customer, no subscription and no open session, and each open a Checkout of its own.
  const locked = <T>(key: string, fn: () => Promise<T>) => store.locked(`account ${key}`, fn);

  // Opens Checkout for an account, closing any other it left open first, so two tabs pay once.
  // `refuse` looks at the account's subscriptions and may turn it away.
  function openSession(s: {
    t: string; account: string; acct: Account; planId: string; plan: Plan; back: string; metadata: Record<string, string>; locale: unknown;
    currency?: string; trialEnd?: number; refuse: (subs: Subscription[]) => Response | null;
  }): Promise<Response> {
    return locked(`${s.t} ${s.account}`, async () => {
      const { customer, subs } = await customerOf(s.t, s.account);
      const no = s.refuse(subs);
      if (no) return no;
      for (const o of (await p.stripe<{ data: { id: string }[] }>("GET", "/v1/checkout/sessions", { customer, status: "open", limit: 100 })).data) {
        await p.stripe("POST", `/v1/checkout/sessions/${o.id}/expire`);
      }
      const session = await p.stripe<{ url: string }>("POST", "/v1/checkout/sessions", checkoutSession({
        customer, account: s.account, locale: s.locale, price: await priceOf(s.t, s.planId, s.plan), back: s.back, metadata: s.metadata,
        destination: s.acct.id, feePercent: fee, currency: s.currency, trialEnd: s.trialEnd,
      }));
      return json(200, { url: session.url });
    });
  }

  // A tenant's page sends an account to pay for a plan. Anyone may ask: what
  // it opens is a payment for that account, which only adds to it.
  // A read of Stripe for one account, and nothing written anywhere: the account's customers and
  // subscriptions, answered only by whether Stripe answered. A flag's live check reads Stripe through
  // it as the tester (PRONTO-218: stripe_door's), where every other path writes (a ticket, a session).
  async function probe(req: Request, client: string): Promise<Response> {
    const b = await body(req);
    const t = tenant(b.tenant);
    const account = accountOf(b.account);
    if (!t || !account) return json(400, { error: "tenant and account required" });
    if (!(await perClient(client)) || !(await perTenant(t))) return json(429, { error: "too many probes; try again in a minute" });
    // `transport` is the way the read actually went ("direct" to Stripe, or through the "door"), as noted by
    // the client that answered it; `direct` is its older word for the same, so a flip's check sees whether the
    // door answered.
    await subscriptionsOf(await customersOf(t, account));
    // The transport that actually answered the read, noted by the client that made it: never the request's word.
    const transport = transportUsed();
    // `door` is the word the tenant sent for its reader (its flag), when it sent one, so a check sees
    // that the tenant asked even where the broker goes only one way (the stand-in).
    return json(200, { ok: true, direct: transport === "direct", ...(transport ? { transport } : {}), ...(typeof b.door === "boolean" ? { door: b.door } : {}) });
  }

  // Which transport a call to Stripe would take for the door word this request carries, from the same route
  // selection (the very function a call's dispatch asks), and nothing else: no read of Stripe, no write, no
  // account. Limited apart from every other route, with a capped body.
  async function routeOf(req: Request, client: string): Promise<Response> {
    const text = await readCapped(req.body, RULES.routeLimits.bodyMax, req.headers.get("content-length"));
    if (text === null) return json(413, { error: "too large" });
    if (!(await routeClient(client)) || !(await routeAll())) return json(429, { error: "too many requests; try again in a minute" });
    let b: { tenant?: unknown } = {};
    try {
      const v = JSON.parse(text || "{}");
      if (typeof v === "object" && v !== null) b = v;
    } catch { /* no tenant: refused below */ }
    if (!tenant(b.tenant)) return json(400, { error: "tenant required" });
    return json(200, { transport: (await (p.stripe as Routed).route?.()) ?? null });
  }

  async function checkout(req: Request, client: string): Promise<Response> {
    const b = await body(req);
    const t = tenant(b.tenant);
    const account = accountOf(b.account);
    if (!t || !account) return json(400, { error: "tenant and account required" });
    if (!(await perClient(client)) || !(await perTenant(t))) return json(429, { error: "too many checkouts; try again in a minute" });
    const back = returnTo(t, b.return);
    if (!back) return json(400, { error: "return is a path on the tenant's origin" });
    const doc = await publishedBy(t);
    if (!doc.ok) {
      console.error(`billing: ${doc.error}`);
      return json(409, { error: "the tenant's billing document is unavailable" });
    }
    const planId = String(b.plan ?? "");
    const plan = Object.hasOwn(doc.doc.plans, planId) ? doc.doc.plans[planId] : undefined;
    if (!plan) return json(400, { error: `plan is one of ${Object.keys(doc.doc.plans).join(", ")}` });
    const acct = await connectedAccount(t);
    if (!payable(acct)) return json(409, { error: "the tenant's payouts are not set up" });
    const currency = typeof b.currency === "string" && Object.hasOwn(plan.prices, b.currency) ? b.currency : undefined;
    return await openSession({
      t, account, acct, planId, plan, back, metadata: { tenant: t, account, plan: planId }, locale: b.locale, currency,
      refuse: (subs) => entitlementOf(subs, t, account, planId).active ? json(409, { error: "already subscribed" }) : null,
    });
  }

  // What an account consented to, given back by its tenant for the ticket the tenant minted: the
  // tenant's own word that the account asked, signed in, with the flag on. A ticket is good once.
  async function consentOf(t: string, account: string, ticket: unknown): Promise<Consent | Response> {
    if (typeof ticket !== "string" || ticket.length < 16 || ticket.length > 200) return json(400, { error: "ticket required" });
    let res: Response;
    try {
      res = await fetcher(`${t}${CONSENT_PATH}`, {
        method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify({ account, ticket }), redirect: "manual", signal: AbortSignal.timeout(10_000),
      });
    } catch {
      console.error(`billing: ${t}${CONSENT_PATH} unreachable`);
      return json(502, { error: "the tenant is unavailable" });
    }
    if (res.status !== 200) {
      await res.body?.cancel();
      if (res.status === 404) return json(403, { error: "ticket refused" });
      console.error(`billing: ${t}${CONSENT_PATH} answered ${res.status}`);
      return json(502, { error: "the tenant is unavailable" });
    }
    const text = await readCapped(res.body, 4096, res.headers.get("content-length"));
    let c: Record<string, unknown> | null = null;
    try {
      c = text === null ? null : JSON.parse(text);
    } catch { /* not JSON: refused below */ }
    if (typeof c !== "object" || c === null) return json(502, { error: "the tenant's consent is unreadable" });
    const str = (v: unknown) => (typeof v === "string" ? v : null);
    return { plan: str(c.plan), amount: Number.isInteger(c.amount) ? c.amount as number : null, currency: str(c.currency), charges_at: str(c.charges_at), terms: str(c.terms) };
  }

  // What the broker needs of a trial request: the tenant's document with a trial in it, and a
  // ticket the tenant stands behind. A broker that knows no /trial/* answers 404 to all of it, so
  // an old broker never charges for what a new page promised free.
  async function trialAsk(b: Record<string, unknown>, client: string) {
    const t = tenant(b.tenant);
    const account = accountOf(b.account);
    if (!t || !account) return { err: json(400, { error: "tenant and account required" }) };
    if (!(await trialClient(client))) return { err: json(429, { error: "too many requests; try again in a minute" }) };
    const doc = await publishedBy(t);
    if (!doc.ok) {
      console.error(`billing: ${doc.error}`);
      return { err: json(409, { error: "the tenant's billing document is unavailable" }) };
    }
    if (!doc.doc.trial) return { err: json(404, { error: "no trial" }) };
    const consent = await consentOf(t, account, b.ticket);
    if (consent instanceof Response) return { err: consent };
    if (!(await perTenant(t))) return { err: json(429, { error: "too many requests; try again in a minute" }) };
    return { t, account, doc: doc.doc, trial: doc.doc.trial, consent };
  }

  // The plans an account may take as a trial, priced and dated: none once it has held a plan.
  async function trialOffer(req: Request, client: string): Promise<Response> {
    const b = await body(req);
    const r = await trialAsk(b, client);
    if (r.err) return r.err;
    const { t, account, doc, trial } = r;
    const acct = await connectedAccount(t);
    if (!payable(acct)) return json(409, { error: "the tenant's payouts are not set up" });
    if (trialSpent(await subscriptionsOf(await customersOf(t, account)), t, account)) return json(200, { eligible: false, why: "used", offers: [] });
    const charges = chargesAt(new Date(), trial.months).toISOString();
    return json(200, {
      eligible: true,
      offers: trial.plans.map((id) => {
        const plan = doc.plans[id];
        const currency = typeof b.currency === "string" && Object.hasOwn(plan.prices, b.currency) ? b.currency : Object.keys(plan.prices)[0];
        return { plan: id, name: plan.name, amount: plan.prices[currency as keyof Plan["prices"]], currency, interval: plan.interval, months: trial.months, charges_at: charges };
      }),
    });
  }

  // A trial: the one the account consented to, which the ticket gave back, is what Stripe gets.
  async function trialCheckout(req: Request, client: string): Promise<Response> {
    const b = await body(req);
    const r = await trialAsk(b, client);
    if (r.err) return r.err;
    const { t, account, doc, consent } = r;
    const back = returnTo(t, b.return);
    if (!back) return json(400, { error: "return is a path on the tenant's origin" });
    const checked = consentChecked(consent, doc);
    if (!checked.ok) return json(checked.kind === "stale" ? 409 : 400, { error: checked.error });
    const acct = await connectedAccount(t);
    if (!payable(acct)) return json(409, { error: "the tenant's payouts are not set up" });
    const metadata = { tenant: t, account, plan: checked.plan, trial: "1", trial_amount: String(checked.amount), trial_currency: checked.currency };
    return await openSession({
      t, account, acct, planId: checked.plan, plan: checked.def, back, metadata, locale: b.locale, currency: checked.currency, trialEnd: checked.endsAt,
      refuse: (subs) => trialSpent(subs, t, account) ? json(409, { error: "used" }) : null,
    });
  }

  // What only an account's tenant holds the token for: its portal at Stripe,
  // and its entitlement read again, for a tenant that missed a push.
  async function managed(b: Record<string, unknown>): Promise<{ t: string; account: string } | Response> {
    const t = tenant(b.tenant);
    const account = accountOf(b.account);
    if (!t || !account || typeof b.manage !== "string") return json(400, { error: "tenant, account and manage required" });
    if (!same(b.manage, await manageTokenOf(manageKey, t, account))) return json(403, { error: "manage token refused" });
    return { t, account };
  }

  let portalConfiguration: string | undefined;
  async function portal(req: Request): Promise<Response> {
    const b = await body(req);
    const m = await managed(b);
    if (m instanceof Response) return m;
    const back = returnTo(m.t, b.return);
    if (!back) return json(400, { error: "return is a path on the tenant's origin" });
    const [customer] = await customersOf(m.t, m.account);
    if (!customer) return json(404, { error: "no subscription" });
    portalConfiguration ??= (await p.stripe<{ id: string }>("POST", "/v1/billing_portal/configurations", {
      business_profile: { headline: "Your subscription" },
      features: {
        subscription_cancel: { enabled: true, mode: "at_period_end" },
        payment_method_update: { enabled: true },
        invoice_history: { enabled: true },
      },
    })).id;
    const session = await p.stripe<{ url: string }>("POST", "/v1/billing_portal/sessions", { customer, return_url: back, configuration: portalConfiguration });
    return json(200, { url: session.url });
  }

  async function resync(req: Request): Promise<Response> {
    const b = await body(req);
    const m = await managed(b);
    if (m instanceof Response) return m;
    if (typeof b.plan !== "string" || !new RegExp(RULES.plan.id).test(b.plan)) return json(400, { error: "plan required" });
    return json(200, { token: (await entitlement(m.t, m.account, b.plan)).token });
  }

  // What Stripe says changed, read again from Stripe and pushed to the tenant
  // as the account's entitlement; answered once the tenant has taken it, and
  // pushed again if Stripe changed while it was on its way. A tenant that
  // refuses it is told no more of it: its own fault is not every tenant's.
  // A trial whose first charge failed ends at once: no dunning, and no charge a retry setting
  // of the operator's dashboard would make later. Read again from Stripe, so an event that
  // lags a subscription already ended asks nothing. One subscription's end is handled by one caller at
  // a time, in any replica; another event for it meanwhile leaves it to that one.
  // Whether it ran: false when another caller holds the subscription, so the event is not done.
  // An invoice call tried again (three times in all) when it fails in a way that may pass: a 429, a 5xx or no answer.
  async function invoiceCall<T>(call: () => Promise<T>): Promise<T> {
    for (let attempt = 1;; attempt++) {
      try {
        return await call();
      } catch (e) {
        // A 429, a 5xx, no answer (TypeError) or the transport's own deadline (TimeoutError) may pass.
        const transient = e instanceof StripeError ? e.status === 429 || e.status >= 500
          : e instanceof TypeError || (e instanceof DOMException && e.name === "TimeoutError");
        if (!transient || attempt >= 3) throw e;
        await new Promise((r) => setTimeout(r, 50 * attempt));
      }
    }
  }
  // Record the event finished under this caller's claim. False when the claim was lost (another caller took the
  // row after the lease ran out) and the store does not say the event is finished: not recorded, so not answered 200.
  async function finished(id: string, token: string): Promise<boolean> {
    if (await store.complete("stripe event", id, token, EVENT_KEPT_MS)) return true;
    const again = await store.claim("stripe event", id, EVENT_LEASE_MS);
    if (again.state === "done") return true;
    return again.state === "claimed" && await store.complete("stripe event", id, again.token, EVENT_KEPT_MS);
  }
  const ending = async (id: string, fn: () => Promise<void>): Promise<boolean> =>
    (await store.exclusive(`ending ${id}`, async () => { await fn(); return true; })) === true;
  async function endFailedTrial(event: Subscription): Promise<boolean> {
    if (event.metadata?.trial !== "1" || (event.status !== "past_due" && event.status !== "unpaid")) return true;
    return await ending(event.id, async () => {
      const fresh = await p.stripe<Subscription>("GET", `/v1/subscriptions/${event.id}`);
      if (!firstChargeFailed(fresh)) return;
      // The failed first invoice must not stay payable: one that was paid since means the charge
      // recovered and the trial stands; an open one is voided. A transient error (429, 5xx, no answer) is
      // tried again and then fails the event, which Stripe sends again: nothing is cancelled until the
      // invoice is known paid or void. A missing invoice permission never keeps a failed trial collectible or
      // a paid plan trapped: a key without Invoices access (403) cannot know the invoice, so the 403 is logged
      // with billing_alert=stripe_invoices_permission_missing (the shipper reads "error" as the level, alert
      // rules match the token) and the cancellation proceeds.
      if (typeof fresh.latest_invoice === "string") {
        const invoice = fresh.latest_invoice;
        try {
          const inv = await invoiceCall(() => p.stripe<{ status: string }>("GET", `/v1/invoices/${invoice}`));
          if (inv.status === "paid") return;
          if (inv.status === "open") await invoiceCall(() => p.stripe("POST", `/v1/invoices/${invoice}/void`));
        } catch (e) {
          if (!(e instanceof StripeError && e.status === 403)) throw e;
          console.error(`billing: error: billing_alert=stripe_invoices_permission_missing the Stripe key has no Invoices permission (403): ${invoice} of ${event.id} is not voided; cancelling the failed trial anyway. Grant the restricted key Invoices write.`);
        }
      }
      await p.stripe("POST", `/v1/subscriptions/${event.id}`, { metadata: { trial_failed: "1" } }, `trial failed ${event.id}`);
      await p.stripe("DELETE", `/v1/subscriptions/${event.id}`);
    });
  }

  // Two Checkouts that raced past the lock (a customer Stripe's search had not found yet, or a lock
  // that gave up waiting) can each start a trial: the newer, still trialing and uncharged, is cancelled
  // at once and marked, so it never shows as the account's trial. The older keeps its trial.
  async function endDuplicateTrial(event: Subscription & { customer: string }, t: string, account: string): Promise<boolean> {
    if (event.metadata.trial !== "1") return true;
    return await ending(event.id, async () => {
      const subs = await subscriptionsOf(await customersOf(t, account, event.customer));
      const mine = subs.find((x) => x.id === event.id);
      if (mine?.status !== "trialing") return;
      const older = subs.some((x) => x.id !== event.id && x.metadata.tenant === t && x.metadata.account === account && x.metadata.trial === "1" &&
        x.metadata.trial_duplicate !== "1" && x.status !== "incomplete" && x.status !== "incomplete_expired" &&
        ((x.created ?? 0) < (mine.created ?? 0) || ((x.created ?? 0) === (mine.created ?? 0) && x.id < mine.id)));
      if (!older) return;
      await p.stripe("POST", `/v1/subscriptions/${event.id}`, { metadata: { trial_duplicate: "1" } }, `trial duplicate ${event.id}`);
      await p.stripe("DELETE", `/v1/subscriptions/${event.id}`);
    });
  }

  async function webhook(req: Request): Promise<Response> {
    const payload = await readCapped(req.body, RULES.bodyLimits.webhook, req.headers.get("content-length"));
    if (payload === null) return json(413, { error: "too large" });
    if (!(await webhookSigned(p.webhookSecret, payload, req.headers.get("stripe-signature")))) return json(400, { error: "signature" });
    const event = JSON.parse(payload) as { id: string; type: string; data: { object: Subscription & { customer: string } } };
    if (!SUBSCRIPTION_EVENTS.has(event.type)) return json(200, { ignored: event.type });
    const sub = event.data.object;
    const t = tenantOf(sub.metadata?.tenant, true);
    const account = accountOf(sub.metadata?.account);
    const plan = sub.metadata?.plan;
    if (!t || !account || !plan) return json(200, { ignored: "not a pronto subscription" });
    // A notice from the mode this tenant does not sell in changes nothing: answered before any claim, trial end or Stripe call.
    if (p.sandboxed && p.sandboxed(unslashed(t)) !== (mode === "sandbox")) {
      console.warn(`billing: a ${mode}-mode notice (${event.type}) is for a tenant that sells in the ${mode === "sandbox" ? "live" : "sandbox"} mode; set aside`);
      return json(200, { ignored: "other mode" });
    }
    if (p.sandboxed) console.log(`billing: a ${mode}-mode notice (${event.type})`);
    // Stripe sends an event again until it is answered, for up to three days, and to every replica
    // alike: one delivered (or refused for good) already is answered so without a second push, and one
    // another replica is working on now is answered 409, for Stripe to send again if that one fails.
    const claim = await store.claim("stripe event", event.id, EVENT_LEASE_MS);
    if (claim.state === "done") return json(200, { duplicate: event.id });
    if (claim.state === "busy") return json(409, { error: "in progress", event: event.id });
    const claimToken = claim.token;
    let kept = false;
    // The processing, then the claim given back unless it was kept; a release that fails is reported, never
    // swallowed: with the processing's own failure, both.
    const run = async (): Promise<Response> => {
      // A subscription another caller is ending now is not ended for this event: it is not done.
      if (!(await endFailedTrial(sub))) return json(409, { error: "subscription busy", event: event.id });
      if (event.type === "customer.subscription.created" && !(await endDuplicateTrial(sub, t, account))) {
        return json(409, { error: "subscription busy", event: event.id });
      }
      let sent: { active: boolean; through: number } | null = null;
      const began = Date.now();
      for (let round = 0; round < 3; round++) {
        // Too slow to push again, never to read what a push that succeeded left: the verification read decides.
        const slow = Date.now() - began > EVENT_LEASE_MS / 4;
        if (slow && !sent) return json(502, { error: "too slow" });
        const { held, token } = await entitlement(t, account, plan, sub.customer);
        if (sent && sent.active === held.active && sent.through === held.through) break;
        if (slow) return json(502, { error: "too slow" });
        const r = await push(t, token);
        if (r.refused && r.gone && mode === "sandbox") {
          // A sandbox tenant is an app's preview, which is taken down when its run ends: its subscriptions stay in
          // Stripe's sandbox and keep sending events to an address that answers 404 for good. Nothing can take the
          // entitlement, so the event is done: answered 200 and remembered, or Stripe's sandbox endpoint fails on
          // every one of them until it disables the endpoint (PRONTO-2887). Not an alert: a preview
          // going away is what previews do. A live tenant never gets this: its 404 stays a loud, never-final refusal.
          console.warn(`billing: sandbox tenant ${t} is gone (${r.why}); ${event.id} is not pushed and is answered done`);
          if (!(await finished(event.id, claimToken))) return json(409, { error: "claim lost", event: event.id });
          kept = true;
          return json(200, { gone: event.id });
        }
        if (r.refused) {
          // A refusal is never a quiet 200, and never final: the delivery is answered non-2xx so Stripe sends it
          // again, the claim is released (the finally below) so the resend tries the tenant again, and every refusal
          // logs the alert token. The event is never marked done by a refusal; Stripe's own retry horizon ends it.
          console.error(`billing: error: billing_alert=entitlement_refused account=${account} event=${event.id} tenant=${t} ${r.why}; answering non-2xx so Stripe sends it again`);
          return json(502, { error: "tenant refused the entitlement", event: event.id });
        }
        if (!r.taken) {
          console.error(`billing: ${t}${EVENTS_PATH} ${r.why} for ${event.id}`);
          return json(502, { error: `tenant ${r.why}` });
        }
        sent = held;
      }
      if (!(await finished(event.id, claimToken))) return json(409, { error: "claim lost", event: event.id });
      kept = true;
      return json(200, { delivered: event.id });
    };
    let response: Response, failure: { error: unknown } | null = null;
    try {
      response = await run();
    } catch (e) {
      failure = { error: e };
    }
    // Anything but delivered or refused for good (a 502, a throw, a busy subscription) gives the claim back,
    // so Stripe's next send is not made to wait out the lease. Only this claim's own token is let go.
    if (!kept) {
      try {
        await store.forget("stripe event", event.id, claimToken);
      } catch (release) {
        throw failure ? new AggregateError([failure.error, release], `event ${event.id}: processing failed and its lease was not released`) : release;
      }
    }
    if (failure) throw failure.error;
    return response!;
  }


  // What an iOS app's player bought through StoreKit (appstore.ts): the signed transaction its device sends, and Apple's
  // own notifications of what happened to it later. Neither is believed: each is checked as Apple's, and the subscription is
  // read again from Apple's Server API. Answered 200 only once the tenant has taken the entitlement.
  async function appBody(req: Request): Promise<Record<string, unknown> | Response> {
    const text = await readCapped(req.body, RULES.bodyLimits.appstore, req.headers.get("content-length"));
    if (text === null) return json(413, { error: "too large" });
    try {
      const v = JSON.parse(text);
      if (typeof v === "object" && v !== null && !Array.isArray(v)) return v;
    } catch { /* refused below */ }
    return json(400, { error: "a JSON object required" });
  }

  /** Reads Apple again for the account's plan, keeps what it holds, and pushes the entitlement (Stripe's beside it) to the tenant. */
  async function settleApp(t: string, account: string, plan: string, source: string, app: Parameters<NonNullable<typeof apps>["refresh"]>[0], tx: Parameters<NonNullable<typeof apps>["refresh"]>[1]): Promise<{ active: boolean; through: number } | Response> {
    const subscription = await apps!.refresh(app, tx, account, plan);
    const { held, token } = await entitlement(t, account, plan);
    const r = await push(t, token);
    if (r.refused) {
      console.error(`billing: error: billing_alert=entitlement_refused account=${account} source=appstore ${source} tenant=${t} ${r.why}`);
      return json(502, { error: "tenant refused the entitlement" });
    }
    if (!r.taken) {
      console.error(`billing: ${t}${EVENTS_PATH} ${r.why} for ${source}`);
      return json(502, { error: `tenant ${r.why}` });
    }
    // The tenant gets the combined entitlement, but another purchase cannot confirm this claim.
    return subscription.active ? held : subscription;
  }

  // Runs `work` under a claim of (kind, id), which every replica shares: finished once, and given back for another try when
  // the work fails, so a retry is not made to wait out the lease.
  async function once(kind: string, id: string, work: () => Promise<Response>): Promise<Response> {
    const claim = await store.claim(kind, id, EVENT_LEASE_MS);
    if (claim.state === "done") return json(kind === "appstore transaction" ? 409 : 200, kind === "appstore transaction" ? { error: "replayed" } : { duplicate: id });
    if (claim.state === "busy") return json(409, { error: "in progress" });
    let kept = false;
    try {
      const res = await work();
      if (res.ok) {
        if (!(await store.complete(kind, id, claim.token, EVENT_KEPT_MS))) return json(409, { error: "claim lost" });
        kept = true;
      }
      return res;
    } finally {
      if (!kept) await store.forget(kind, id, claim.token);
    }
  }

  // A signed transaction a player's device sends for an account: refused unless it is Apple's, of a bundle the operator tied to
  // this tenant, in an environment that counts, of a product that is a plan, bought for this account, neither revoked nor
  // expired, and not one taken already.
  async function appTransaction(req: Request, client: string): Promise<Response> {
    const b = await appBody(req);
    if (b instanceof Response) return b;
    const t = tenant(b.tenant);
    const account = accountOf(b.account);
    if (!t || !account) return json(400, { error: "tenant and account required" });
    if (!(await perClient(client)) || !(await perTenant(t))) return json(429, { error: "too many requests; try again in a minute" });
    const tx = transactionOf(await verifySigned(b.transaction, apps!.config.roots, apps!.now()));
    const { app, plan } = appOf(apps!.config, tx);
    if (app.tenant !== t) return json(403, { error: "bundle refused" });
    if (!plan) return json(400, { error: "product refused" });
    if (tx.appAccountToken !== account) return json(403, { error: "the transaction is another account's" });
    if (tx.revocationDate !== null) return json(409, { error: "revoked" });
    if (tx.expiresDate === null || tx.expiresDate <= apps!.now()) return json(409, { error: "expired" });
    return await once("appstore transaction", tx.transactionId, async () => {
      const held = await settleApp(t, account, plan, `transaction ${tx.transactionId}`, app, tx);
      // A claim Apple does not confirm holds nothing: refused, and given back, so the player may try again.
      if (held instanceof Response) return held;
      return held.active ? json(200, { ok: true, plan, active: true, through: held.through }) : json(409, { error: "not active at the App Store" });
    });
  }

  // What Apple says happened to a subscription (App Store Server Notifications v2). The notification says which
  // subscription changed; Apple's Server API says how it stands now.
  const NOTIFIED = new Set([
    "SUBSCRIBED", "DID_RENEW", "EXPIRED", "DID_FAIL_TO_RENEW", "GRACE_PERIOD_EXPIRED", "REFUND", "REVOKE", "REFUND_REVERSED",
    "DID_CHANGE_RENEWAL_STATUS", "OFFER_REDEEMED",
  ]);
  async function appNotification(req: Request, client: string): Promise<Response> {
    const b = await appBody(req);
    if (b instanceof Response) return b;
    if (!(await store.take(`appstore client ${mode}`, client, 120, 60_000))) return json(429, { error: "too many requests; try again in a minute" });
    const note = await verifySigned(b.signedPayload, apps!.config.roots, apps!.now());
    const data = (typeof note.data === "object" && note.data !== null ? note.data : {}) as Record<string, unknown>;
    const { app } = appOf(apps!.config, { bundleId: String(data.bundleId ?? ""), environment: String(data.environment ?? "") });
    const type = String(note.notificationType ?? "");
    const id = typeof note.notificationUUID === "string" && note.notificationUUID.length > 0 && note.notificationUUID.length <= 64 ? note.notificationUUID : null;
    if (!id) return json(400, { error: "notificationUUID required" });
    if (!NOTIFIED.has(type)) return json(200, { ignored: type });
    const tx = transactionOf(await verifySigned(data.signedTransactionInfo, apps!.config.roots, apps!.now()));
    if (tx.bundleId !== app.bundleId || tx.environment !== data.environment) return json(403, { error: "bundle refused" });
    const plan = Object.hasOwn(app.products, tx.productId) ? app.products[tx.productId] : null;
    const account = tx.appAccountToken;
    if (!plan || !account) return json(200, { ignored: "not a pronto subscription" });
    return await once("appstore notification", id, async () => {
      const held = await settleApp(app.tenant, account, plan, `notification ${id} ${type}`, app, tx);
      return held instanceof Response ? held : json(200, { delivered: id });
    });
  }

  const clientOf = (req: Request, info?: Deno.ServeHandlerInfo) => clientAddress(req, (info?.remoteAddr as Deno.NetAddr | undefined)?.hostname ?? "", p.tunnelAddress);

  return async function handler(req: Request, info?: Deno.ServeHandlerInfo): Promise<Response> {
    const url = new URL(req.url);
    const path = url.pathname;
    // An unknown path, a method that path does not take, and /route without the door asked are answered before any
    // body is read.
    const refusal = endpointRefusal(req.method, path, p.doorAsked === true, apps !== undefined);
    if (refusal) return refusal;
    try {
      if (req.method === "GET" && path === "/jwks") return json(200, { keys: [signing.publicJwk] });
      if (req.method === "POST" && path === "/onboard") return await onboard(req);
      if (req.method === "GET" && path === "/onboarded") return await onboarded(url);
      if (req.method === "POST" && path === "/checkout") {
        return await checkout(req, clientOf(req, info));
      }
      if (req.method === "POST" && (path === "/trial/offer" || path === "/trial/checkout")) {
        const client = clientOf(req, info);
        return await (path === "/trial/offer" ? trialOffer(req, client) : trialCheckout(req, client));
      }
      if (req.method === "POST" && path === "/portal") return await portal(req);
      if (req.method === "POST" && path === "/route") {
        return await routeOf(req, clientOf(req, info));
      }
      if (req.method === "POST" && path === "/probe") {
        return await probe(req, clientOf(req, info));
      }
      if (req.method === "POST" && path === "/resync") return await resync(req);
      if (req.method === "POST" && path === "/stripe") return await webhook(req);
      if (req.method === "POST" && (path === "/appstore" || path === "/appstore/transaction")) {
        const client = clientOf(req, info);
        return await (path === "/appstore" ? appNotification(req, client) : appTransaction(req, client));
      }
      if (req.method === "GET" && path === "/health") return json(200, { ok: true });
      return json(404, { error: "not found" });
    } catch (e) {
      if (e instanceof StripeError) {
        console.error(`billing: stripe ${e.status} ${e.code}: ${e.message}`);
        return json(502, { error: "stripe refused" });
      }
      if (e instanceof AppStoreRefused) return json(e.status, { error: e.message });
      console.error(e);
      return json(500, { error: "internal error" });
    }
  };
}

/** One broker answering in two of Stripe's modes: a tenant `sandboxed` names (an app's previews,
 * say) sells through the sandbox's key, every other through the live one. Each mode is a broker
 * of its own over one issuer and signing key, so a tenant checks either's entitlements alike; a
 * request goes to the mode its tenant is in, and Stripe's webhook to the mode whose secret signed
 * it. What names no tenant (/jwks, /health) is the live broker's. */
export function twoModes(p: {
  live: (req: Request, info?: Deno.ServeHandlerInfo) => Promise<Response>;
  sandbox: (req: Request, info?: Deno.ServeHandlerInfo) => Promise<Response>;
  sandboxed: (tenant: string) => boolean;
  sandboxWebhookSecret: string;
  /** As broker's: whether /route exists. */
  doorAsked?: boolean;
  /** Whether the brokers have the App Store (their `appstore`): its two paths exist. */
  appstore?: boolean;
  /** The App Store's configuration, when the brokers have it: Apple's notification names no tenant, so its bundle's tenant chooses the mode. */
  appstoreConfig?: AppStoreConfig;
}) {
  return async function handler(request: Request, info?: Deno.ServeHandlerInfo): Promise<Response> {
    // The capped body is read once, here, before a broker is chosen, and the chosen broker is handed the request with
    // that body already read: no second read, and an oversized one is a 413 as soon as the cap is passed.
    const capped = await withCappedBody(request, p.doorAsked === true, p.appstore === true);
    if (capped instanceof Response) return capped;
    const req = capped;
    const url = new URL(req.url), path = url.pathname;
    let tenant: unknown = null;
    if (req.method === "GET" && path === "/onboarded") tenant = url.searchParams.get("tenant");
    else if (req.method === "POST" && path === "/stripe") {
      const payload = await req.clone().text();
      const sandboxSigned = await webhookSigned(p.sandboxWebhookSecret, payload, req.headers.get("stripe-signature"));
      return (sandboxSigned ? p.sandbox : p.live)(req, info);
    } else if (req.method === "POST" && path === "/appstore" && p.appstoreConfig) {
      // Apple's notification carries no tenant: its bundle's tenant (the configuration's, one per bundle) is the one it is for.
      tenant = tenantOfNotification(p.appstoreConfig, await req.clone().text());
    } else if (bodyLimitOf(req.method, path) !== undefined) {
      // Read as the broker of the route reads it: /route and the App Store's transaction read JSON whatever the content
      // type says, every other route by content type. Both modes read a request's tenant the same way.
      if (path === "/route" || path === "/appstore/transaction") {
        try {
          tenant = JSON.parse(await req.clone().text())?.tenant;
        } catch { /* the broker refuses it */ }
      } else tenant = (await body(req.clone())).tenant;
    }
    return (typeof tenant === "string" && p.sandboxed(unslashed(tenant)) ? p.sandbox : p.live)(req, info);
  };
}

if (import.meta.main) {
  const env = (k: string) => Deno.env.get(k);
  if (Deno.args[0] === "keygen") {
    console.log(await newSigningKey());
    Deno.exit(0);
  }
  const issuer = env("BROKER_ISSUER");
  const secret = env("BROKER_SECRET");
  if (!issuer || !secret) throw new Error("BROKER_ISSUER and BROKER_SECRET are required");
  const port = Number(env("PORT") ?? 28463);
  const { stripe, switched, askedDoor, forAccount, tracked } = await import("./stripe.ts");
  // Once per platform account: the one endpoint Stripe sends every app's
  // subscriptions to, whose secret STRIPE_WEBHOOK_SECRET then holds.
  if (Deno.args[0] === "webhook") {
    const key = env("STRIPE_SECRET_KEY");
    if (!key) throw new Error("STRIPE_SECRET_KEY is required");
    const made = await stripe({ key })<{ secret: string }>("POST", "/v1/webhook_endpoints", {
      url: `${issuer.replace(/\/$/, "")}/stripe`, enabled_events: [...SUBSCRIPTION_EVENTS], description: "pronto-billing broker",
    });
    console.log(`STRIPE_WEBHOOK_SECRET=${made.secret}`);
    Deno.exit(0);
  }
  // One store for the live broker and its sandbox: the database at DATABASE_URL (metal.nu), else memory.
  const { storeFrom } = await import("./store.ts");
  if (env("DATABASE_URL") && !env("BILLING_SIGNING_KEY")) {
    throw new Error("BILLING_SIGNING_KEY is required with DATABASE_URL: replicas of one database must sign with one key");
  }
  const settings = {
    issuer, secret, signingKey: env("BILLING_SIGNING_KEY"), feePercent: Number(env("BILLING_FEE_PERCENT") ?? 0), store: await storeFrom(env), doorAsked: env("STRIPE_DOOR_ASKED") === "1", tunnelAddress: tunnelAddressOn(env("BILLING_TUNNEL_ADDRESS")),
    appstore: await appstoreConfigFrom(env),
  };
  // A live broker serves a sandbox app only for a tenant it holds in Stripe's sandbox (L1): refused at start, not at the first purchase.
  const sandboxTenants = env("BILLING_SANDBOX_TENANTS"), sandboxKey = env("STRIPE_SANDBOX_SECRET_KEY");
  const key = env("STRIPE_SECRET_KEY");
  // Off by default: set (by metal.nu --airlock), every Stripe call goes through the airlock's door at
  // this address, which holds the keys, and the broker holds none (PRONTO-135).
  const door = env("STRIPE_DOOR")?.replace(/\/$/, "");
  // A door with no webhook secret on a localhost issuer is the stand-in's (PRONTO-270): the real
  // Stripe's needs its webhook's secret.
  const standIn = !key && !env("STRIPE_WEBHOOK_SECRET") && /^https?:\/\/localhost(:\d+)?$/.test(issuer.replace(/\/$/, ""));
  // The condition the sandbox broker starts on, and the one checkSandboxApps asks: a tenant pattern alone serves its tenants live, and the
  // stand-in starts one broker and no sandbox whatever the door or the sandbox key say.
  const hasSandbox = !standIn && Boolean(sandboxKey || (door && sandboxTenants));
  if (settings.appstore) checkSandboxApps(settings.appstore, { issuer, sandboxTenants, hasSandbox, underTest: env("BILLING_UNDER_TEST") });
  // While it moves (PRONTO-218): the door beside the broker's own key, each call through the door when
  // its request asked for it (`door`, the tenant's flag for its reader); the key leaves the broker once
  // the flag is on for everyone.
  const doorAsked = env("STRIPE_DOOR_ASKED") === "1";
  if (doorAsked && !(door && key)) throw new Error("STRIPE_DOOR_ASKED moves the broker between its key and the door: it needs STRIPE_DOOR and STRIPE_SECRET_KEY");
  if (door && key && !doorAsked) throw new Error("STRIPE_DOOR and STRIPE_SECRET_KEY: through the door, the airlock holds the key and the broker none");
  // Only a broker that is asked which way reads its callers' bodies for it; every request, asked or not, notes the
  // transport that answered its Stripe calls, which /probe reports.
  const asked = <A extends unknown[]>(h: (req: Request, ...rest: A) => Promise<Response>) => doorAsked ? forAccount(h) : tracked(h);
  const client = (k: string | undefined, d: string) =>
    doorAsked ? switched({ direct: stripe({ key: k! }), door: stripe({ door: d }), on: askedDoor }) : door ? stripe({ door: d }) : stripe({ key: k! });
  if (!standIn && (key || door)) {
    const webhookSecret = env("STRIPE_WEBHOOK_SECRET");
    if (!webhookSecret) throw new Error("STRIPE_WEBHOOK_SECRET is required with STRIPE_SECRET_KEY: bin/pronto-billing-broker webhook");
    // Which tenants sell in the sandbox, when one is configured: each broker sets aside a notice of the other mode.
    let pattern: RegExp;
    const sandboxed = hasSandbox ? (t: string) => pattern.test(t) : undefined;
    const live = await broker({ ...settings, stripe: client(key, `${door}/door/stripe`), webhookSecret, sandboxed });
    // A sandbox beside the live account, for the tenants BILLING_SANDBOX_TENANTS matches: an
    // app's previews test a purchase there, with Stripe's test cards, never a live charge.
    // Through the door, the sandbox's key is the airlock's too, behind its door stripe-sandbox.
    if (doorAsked && sandboxTenants && !sandboxKey) throw new Error("STRIPE_DOOR_ASKED with a sandbox needs STRIPE_SANDBOX_SECRET_KEY too: the sandbox's calls go straight to Stripe while the flag is off");
    if (door && sandboxKey && !doorAsked) throw new Error("STRIPE_DOOR and STRIPE_SANDBOX_SECRET_KEY: the airlock holds the sandbox's key too");
    if (hasSandbox) {
      const sandboxWebhookSecret = env("STRIPE_SANDBOX_WEBHOOK_SECRET");
      if (!sandboxWebhookSecret || !sandboxTenants) throw new Error("a sandbox (STRIPE_SANDBOX_SECRET_KEY, or BILLING_SANDBOX_TENANTS through the door) needs STRIPE_SANDBOX_WEBHOOK_SECRET and BILLING_SANDBOX_TENANTS");
      pattern = new RegExp(sandboxTenants);
      const sandbox = await broker({ ...settings, stripe: client(sandboxKey, `${door}/door/stripe-sandbox`), webhookSecret: sandboxWebhookSecret, mode: "sandbox", sandboxed });
      console.warn(`billing: tenants matching ${sandboxTenants} sell through the sandbox`);
      Deno.serve({ port }, asked(twoModes({ live, sandbox, sandboxed: sandboxed!, sandboxWebhookSecret, doorAsked, appstore: settings.appstore !== undefined, appstoreConfig: settings.appstore })));
    } else {
      Deno.serve({ port }, asked(live));
    }
  } else {
    // No Stripe key: a stand-in, on a broker only a developer's machine reaches.
    if (!/^https?:\/\/localhost(:\d+)?$/.test(issuer.replace(/\/$/, ""))) throw new Error("STRIPE_SECRET_KEY is required off localhost");
    if (settings.signingKey) throw new Error("the stand-in signs with a key of its own: unset BILLING_SIGNING_KEY");
    const { fakeStripe } = await import("./fake.ts");
    const fake = fakeStripe(issuer);
    for (const t of (env("BILLING_FAKE_TENANTS") ?? "").split(/[\s,]+/)) if (t) fake.ready(t);
    // Through a door, as on the node (PRONTO-270): the stand-in serves the airlock's door contract
    // beside its pages, at this broker's own address unless STRIPE_DOOR names another on this machine.
    const standInDoor = (door ?? `http://127.0.0.1:${port}`);
    if (!/^http:\/\/(127\.0\.0\.1|localhost)(:\d+)?$/.test(standInDoor)) throw new Error("the stand-in's STRIPE_DOOR is on this machine");
    const handler = await broker({ ...settings, stripe: stripe({ door: `${standInDoor}/door/stripe` }), webhookSecret: fake.webhookSecret });
    fake.connect(handler);
    console.warn(`billing: no STRIPE_SECRET_KEY, so the stand-in at /fake/stripe takes payments, through its door at ${standInDoor}/door/stripe`);
    const served = tracked(handler);
    Deno.serve({ hostname: "127.0.0.1", port }, (req, info) => fake.handle(req) ?? served(req, info));
  }
}
