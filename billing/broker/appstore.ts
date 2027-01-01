// The App Store as a second source of entitlements beside Stripe (PRONTO-1435): an iOS app sells a plan through
// StoreKit, and the broker turns what Apple says into the same entitlement a tenant takes from a Stripe
// subscription (core.ts's entitlementClaims, pushed to EVENTS_PATH).
//
// Nothing a client says is believed. A signed transaction a player's device sends (or a notification Apple
// sends) is checked as Apple's: its ES256 signature, the certificate chain in its header up to a root the
// operator pinned, the two Apple extensions that make a certificate Apple's own for signing, the bundle id the
// operator tied to the tenant, and the environment. Even then it is only a pointer: the entitlement is read
// again from Apple's App Store Server API for the subscription (as a Stripe event is read again from Stripe), so
// a replayed, reordered or forged message can only make the broker ask Apple again. A refund or a revocation
// Apple reports ends the entitlement; a transaction bought for another account (appAccountToken is the account's
// uuid, which the iOS host sets at purchase) is refused.
//
// What it keeps: per tenant, account and plan, the time Apple said each subscription runs to, so that a Stripe
// event for the same account does not lapse what the App Store holds (main.ts merges the two), and which
// transactions and notifications were taken (store.ts).
//
// Inert until configured: APPSTORE_APPS (appstoreConfigFrom) is what turns on the routes and the merge; with it
// unset the broker answers 404 to /appstore and /appstore/transaction and behaves as before.
import { fromBase64url, originOf, readCapped, signEs256 } from "../shared.ts";
import { accountOf } from "./core.ts";
import type { Store } from "./store.ts";
import { RULES } from "../rules.ts";

/** A refusal with the status it is answered with: the caller's fault (4xx) or Apple's channel failing (502). */
export class AppStoreRefused extends Error {
  constructor(readonly status: number, message: string) {
    super(message);
  }
}

/** An iOS app the operator sells through the App Store for one tenant: its bundle id, the tenant (an origin) it
 * answers for, the plan each of its subscription products is, and whether its sandbox purchases count (a
 * rehearsal or TestFlight build; never a live broker's). */
export interface AppStoreApp {
  bundleId: string;
  tenant: string;
  products: Record<string, string>;
  sandbox: boolean;
}

export interface AppStoreConfig {
  apps: AppStoreApp[];
  /** The Apple root certificates that end a chain, PEM (Apple's public "Apple Root CA - G3"). */
  roots: string[];
  /** The App Store Server API key (App Store Connect > Users and Access > Integrations): issuer, key id, the .p8's PEM. */
  issuerId: string;
  keyId: string;
  /** The API key, imported when the configuration is read: a .p8 that is no P-256 key stops the broker at start. */
  key: CryptoKey;
}

/** An App Store Connect .p8 (PKCS8 PEM) as a signing key. */
export const importApiKey = (pem: string): Promise<CryptoKey> =>
  crypto.subtle.importKey("pkcs8", pemDer(pem), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);

/** The configuration from the broker's environment, or undefined when APPSTORE_APPS is not set (the App Store is off).
 * Set, it must be whole and valid: a half-configured broker would take a transaction it cannot check, so it refuses to start. */
export async function appstoreConfigFrom(env: (k: string) => string | undefined): Promise<AppStoreConfig | undefined> {
  const raw = env("APPSTORE_APPS");
  if (!raw) return undefined;
  const need = ["APPSTORE_ROOTS", "APPSTORE_ISSUER_ID", "APPSTORE_KEY_ID", "APPSTORE_KEY"].filter((k) => !env(k));
  if (need.length) throw new Error(`APPSTORE_APPS is set: ${need.join(", ")} must be too`);
  let list: unknown;
  try {
    list = JSON.parse(raw);
  } catch {
    throw new Error("APPSTORE_APPS is a JSON list");
  }
  if (!Array.isArray(list) || list.length === 0) throw new Error("APPSTORE_APPS is a JSON list of at least one app");
  const apps = list.map((a): AppStoreApp => {
    const bundleId = typeof a?.bundleId === "string" && /^[A-Za-z0-9][A-Za-z0-9.-]{0,154}$/.test(a.bundleId) ? a.bundleId : null;
    const tenant = originOf(a?.tenant);
    if (!bundleId || !tenant) throw new Error("each of APPSTORE_APPS has a bundleId and a tenant (an https origin)");
    const products = a.products;
    if (typeof products !== "object" || products === null || Object.keys(products).length === 0) throw new Error(`APPSTORE_APPS ${bundleId}: products maps each product id to a plan`);
    for (const [product, plan] of Object.entries(products)) {
      if (!/^[A-Za-z0-9._-]{1,255}$/.test(product) || typeof plan !== "string" || !new RegExp(RULES.plan.id).test(plan)) throw new Error(`APPSTORE_APPS ${bundleId}: ${product} is not a product id mapped to a plan id`);
    }
    return { bundleId, tenant, products, sandbox: a.sandbox === true };
  });
  if (new Set(apps.map((a) => a.bundleId)).size !== apps.length) throw new Error("APPSTORE_APPS names a bundle id twice");
  const roots = env("APPSTORE_ROOTS")!.match(/-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----/g) ?? [];
  if (roots.length === 0) throw new Error("APPSTORE_ROOTS is Apple's root certificates, PEM");
  for (const r of roots) certOf(pemDer(r));
  let key: CryptoKey;
  try {
    key = await importApiKey(env("APPSTORE_KEY")!);
  } catch {
    throw new Error("APPSTORE_KEY is an App Store Connect .p8: a PKCS8 PEM of a P-256 key");
  }
  return { apps, roots, issuerId: env("APPSTORE_ISSUER_ID")!, keyId: env("APPSTORE_KEY_ID")!, key };
}

/** A sandbox app (its sandbox purchases count) may be served only by a broker that holds its tenant in Stripe's sandbox too: on a live
 * one, a rehearsal build's free purchases would grant a live tenant's plan. `sandboxTenants` is BILLING_SANDBOX_TENANTS's pattern;
 * a pattern without a sandbox broker (`hasSandbox` false) serves its tenants live, so it holds none. The check is skipped only for a
 * localhost issuer under the test harness (BILLING_UNDER_TEST is exactly "1"): on any other issuer that variable changes nothing. */
export function checkSandboxApps(config: Pick<AppStoreConfig, "apps">, o: { issuer: string; sandboxTenants?: string; hasSandbox: boolean; underTest?: string }): void {
  if (o.underTest === "1" && /^https?:\/\/localhost(:\d+)?$/.test(o.issuer.replace(/\/$/, ""))) return;
  const pattern = o.sandboxTenants ? new RegExp(o.sandboxTenants) : null;
  for (const a of config.apps) {
    if (a.sandbox && pattern && pattern.test(a.tenant) && !o.hasSandbox) {
      throw new Error(`APPSTORE_APPS ${a.bundleId} has sandbox: true and BILLING_SANDBOX_TENANTS matches its tenant ${a.tenant}, but no sandbox broker starts, so the tenant is served live: set STRIPE_SANDBOX_SECRET_KEY, or STRIPE_DOOR with the sandbox tenants`);
    }
    if (a.sandbox && !(pattern && pattern.test(a.tenant))) {
      throw new Error(`APPSTORE_APPS ${a.bundleId} has sandbox: true, but its tenant ${a.tenant} is not one BILLING_SANDBOX_TENANTS holds in the sandbox: a live tenant takes no sandbox purchases`);
    }
  }
}

// The extensions Apple puts on the certificates that sign App Store data: on the leaf 1.2.840.113635.100.6.11.1 and on the
// intermediate 1.2.840.113635.100.6.2.1 (the OID's content bytes, hex). Any certificate the same intermediate issued for another
// purpose (an app developer's own, say) lacks the first, and signs no transaction. Read from the certificate's extensions by their
// extnID, never by searching its bytes: those bytes can also sit inside another extension's value, which a requester may choose.
const LEAF_OID = "2a864886f76364060b01";
const INTERMEDIATE_OID = "2a864886f76364060201";
const BASIC_CONSTRAINTS_OID = "551d13";

interface Tlv { tag: number; at: number; start: number; end: number }
/** One DER element at `at` within `buf`, or a refusal when it runs past `end`. */
function tlv(buf: Uint8Array, at: number, end = buf.length): Tlv {
  if (at + 2 > end) throw new Error("der");
  const tag = buf[at];
  let len = buf[at + 1], start = at + 2;
  if (len & 0x80) {
    const n = len & 0x7f;
    if (n < 1 || n > 4 || start + n > end) throw new Error("der");
    len = 0;
    for (let i = 0; i < n; i++) len = len * 256 + buf[start + i];
    start += n;
  }
  if (start + len > end) throw new Error("der");
  return { tag, at, start, end: start + len };
}
const children = (buf: Uint8Array, e: Tlv): Tlv[] => {
  const out: Tlv[] = [];
  for (let at = e.start; at < e.end;) {
    const c = tlv(buf, at, e.end);
    out.push(c);
    at = c.end;
  }
  return out;
};
const hex = (buf: Uint8Array, e: Tlv) => Array.from(buf.subarray(e.start, e.end), (b) => b.toString(16).padStart(2, "0")).join("");

/** A certificate's extensions (tbsCertificate [3]): each extnID as hex, with its value (the OCTET STRING's content). A certificate that
 * does not parse as X.509 DER throws, and is refused by the caller. */
function extensionsOf(raw: Uint8Array): { id: string; value: Tlv }[] {
  const tbs = children(raw, tlv(raw, 0))[0];
  const block = children(raw, tbs).find((f) => f.tag === 0xa3);
  if (!block) return [];
  const list = children(raw, block)[0];
  const out: { id: string; value: Tlv }[] = [];
  for (const ext of children(raw, list)) {
    const [oid, ...rest] = children(raw, ext);
    const value = rest.at(-1);
    if (oid?.tag !== 0x06 || value?.tag !== 0x04) throw new Error("der");
    out.push({ id: hex(raw, oid), value });
  }
  return out;
}
const hasExtension = (raw: Uint8Array, id: string) => extensionsOf(raw).some((e) => e.id === id);

/** A certificate's basicConstraints: whether it is a CA, and the most CAs that may follow it (pathLenConstraint) where it says. */
function constraintsOf(raw: Uint8Array): { ca: boolean; pathLen: number | null } {
  const ext = extensionsOf(raw).find((e) => e.id === BASIC_CONSTRAINTS_OID);
  if (!ext) return { ca: false, pathLen: null };
  let ca = false, pathLen: number | null = null;
  for (const f of children(raw, tlv(raw, ext.value.start, ext.value.end))) {
    if (f.tag === 0x01) ca = raw[f.start] !== 0;
    else if (f.tag === 0x02) pathLen = Array.from(raw.subarray(f.start, f.end)).reduce((n, b) => n * 256 + b, 0);
  }
  return { ca, pathLen };
}

const decoder = new TextDecoder();

// X.509 read here, by the DER walker above, and its signatures checked with WebCrypto: the runtime's own X509Certificate
// implements none of this on every deno the broker runs on (the image's 2.5.0 lacks verify), and the walker already has
// to read the extensions.
interface Cert {
  raw: Uint8Array<ArrayBuffer>;
  /** tbsCertificate, header included: what the issuer signed. */
  tbs: Uint8Array<ArrayBuffer>;
  /** The signatureAlgorithm's OID (hex), and whether tbsCertificate's own `signature` field says the same. */
  sigOid: string;
  sigConsistent: boolean;
  /** signatureValue: a DER ECDSA signature. */
  signature: Uint8Array<ArrayBuffer>;
  /** SubjectPublicKeyInfo, header included. */
  spki: Uint8Array<ArrayBuffer>;
  notBefore: number;
  notAfter: number;
}
function pemDer(pem: string): Uint8Array<ArrayBuffer> {
  return Uint8Array.from(atob(pem.replace(/-----[A-Z ]+-----|\s/g, "")), (c) => c.charCodeAt(0));
}
function timeOf(raw: Uint8Array, e: Tlv): number {
  const t = decoder.decode(raw.subarray(e.start, e.end));
  const m = (e.tag === 0x17 ? /^(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)Z$/ : /^(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)Z$/).exec(t);
  if ((e.tag !== 0x17 && e.tag !== 0x18) || !m) throw new Error("der");
  const y = e.tag === 0x17 ? (Number(m[1]) >= 50 ? 1900 : 2000) + Number(m[1]) : Number(m[1]);
  const [mo, d, h, mi, sec] = m.slice(2).map(Number);
  // Date.UTC carries a date that does not exist into the next month or day (month 13, 31 April, 29 February of a common year).
  if (mo < 1 || mo > 12 || d < 1 || d > new Date(Date.UTC(y, mo, 0)).getUTCDate() || h > 23 || mi > 59 || sec > 59) throw new Error("der");
  return Date.UTC(y, mo - 1, d, h, mi, sec);
}
/** A certificate's parts, or a throw when it is not an X.509 DER certificate. */
function certOf(raw: Uint8Array<ArrayBuffer>): Cert {
  const top = tlv(raw, 0);
  if (top.tag !== 0x30 || top.end !== raw.length) throw new Error("der");
  const [tbs, alg, sig] = children(raw, top);
  if (!tbs || !alg || sig?.tag !== 0x03 || tbs.tag !== 0x30 || alg.tag !== 0x30) throw new Error("der");
  const fields = children(raw, tbs);
  const at = fields[0]?.tag === 0xa0 ? 1 : 0; // the optional version comes first
  const [, inner, , validity, , spki] = fields.slice(at);
  if (!inner || !validity || !spki || spki.tag !== 0x30) throw new Error("der");
  const [notBefore, notAfter] = children(raw, validity);
  const [oid] = children(raw, alg);
  if (oid?.tag !== 0x06 || !notBefore || !notAfter || raw[sig.start] !== 0) throw new Error("der");
  const same = (a: Tlv, b: Tlv) => raw.subarray(a.at, a.end).length === raw.subarray(b.at, b.end).length && raw.subarray(a.at, a.end).every((x, i) => x === raw[b.at + i]);
  return {
    raw, tbs: raw.slice(tbs.at, tbs.end), sigOid: hex(raw, oid), sigConsistent: same(alg, inner), signature: raw.slice(sig.start + 1, sig.end),
    spki: raw.slice(spki.at, spki.end), notBefore: timeOf(raw, notBefore), notAfter: timeOf(raw, notAfter),
  };
}
const fresh = (c: Cert, at: number) => c.notBefore <= at && at <= c.notAfter;
const sameBytes = (a: Uint8Array, b: Uint8Array) => a.length === b.length && a.every((x, i) => x === b[i]);

// ecdsa-with-SHA256 and ecdsa-with-SHA384: the only signatures a certificate of the chain may carry.
const SIGNATURE_HASH: Record<string, string> = { "2a8648ce3d040302": "SHA-256", "2a8648ce3d040303": "SHA-384" };
const CURVES = [{ namedCurve: "P-256", n: 32 }, { namedCurve: "P-384", n: 48 }] as const;

/** An ECDSA signature in DER (SEQUENCE of two INTEGERs) as the raw r‖s WebCrypto takes, n bytes each. */
export function rawSignature(der: Uint8Array, n: number): Uint8Array<ArrayBuffer> {
  const top = tlv(der, 0);
  const [r, s, ...more] = children(der, top);
  if (top.tag !== 0x30 || top.end !== der.length || !r || !s || more.length || r.tag !== 0x02 || s.tag !== 0x02) throw new Error("der");
  const out = new Uint8Array(2 * n);
  for (const [i, e] of [r, s].entries()) {
    // An INTEGER in DER: not empty, not negative, and a leading zero byte only where the next byte's high bit needs it.
    if (e.end === e.start || der[e.start] & 0x80 || (e.end - e.start > 1 && der[e.start] === 0 && !(der[e.start + 1] & 0x80))) throw new Error("der");
    const from = e.start + (der[e.start] === 0 && e.end - e.start > 1 ? 1 : 0);
    if (e.end - from > n) throw new Error("der");
    out.set(der.subarray(from, e.end), i * n + n - (e.end - from));
  }
  return out;
}

/** Whether `issuer` signed `child`: its public key (P-256 or P-384), child's tbsCertificate, and the hash its signatureAlgorithm names. */
async function signedBy(child: Cert, issuer: Cert): Promise<boolean> {
  const hash = Object.hasOwn(SIGNATURE_HASH, child.sigOid) ? SIGNATURE_HASH[child.sigOid] : undefined;
  if (!hash || !child.sigConsistent) return false;
  for (const curve of CURVES) {
    let key: CryptoKey;
    try {
      key = await crypto.subtle.importKey("spki", issuer.spki, { name: "ECDSA", namedCurve: curve.namedCurve }, false, ["verify"]);
    } catch {
      continue;
    }
    try {
      return await crypto.subtle.verify({ name: "ECDSA", hash }, key, rawSignature(child.signature, curve.n), child.tbs);
    } catch {
      return false;
    }
  }
  return false;
}

/** The payload of a JWS Apple signed, or a refusal: ES256 only, a chain in `x5c` (leaf first) whose every link is
 * signed by the next and valid now, ending at a root the operator pinned (the chain's own last certificate, or one a
 * pinned root signed), carrying Apple's two extensions; the signature made by the leaf. */
export async function verifySigned(jws: unknown, roots: readonly string[], now: number): Promise<Record<string, unknown>> {
  const refuse = (why: string) => new AppStoreRefused(403, `signed data refused: ${why}`);
  if (typeof jws !== "string" || jws.length > RULES.bodyLimits.appstore) throw new AppStoreRefused(400, "signed data required");
  const parts = jws.split(".");
  if (parts.length !== 3) throw new AppStoreRefused(400, "signed data is a JWS");
  let head: { alg?: unknown; x5c?: unknown }, payload: unknown, signature: Uint8Array<ArrayBuffer>;
  try {
    head = JSON.parse(decoder.decode(fromBase64url(parts[0])));
    payload = JSON.parse(decoder.decode(fromBase64url(parts[1])));
    signature = fromBase64url(parts[2]);
  } catch {
    throw new AppStoreRefused(400, "signed data is a JWS");
  }
  if (head.alg !== "ES256") throw refuse("algorithm");
  if (!Array.isArray(head.x5c) || head.x5c.length < 2 || head.x5c.length > 4 || !head.x5c.every((c) => typeof c === "string")) throw refuse("certificate chain");
  let chain: Cert[];
  try {
    chain = (head.x5c as string[]).map((c) => certOf(Uint8Array.from(atob(c), (ch) => ch.charCodeAt(0))));
  } catch {
    throw refuse("certificate chain");
  }
  if (!chain.every((c) => fresh(c, now))) throw refuse("a certificate is not valid now");
  for (let i = 0; i + 1 < chain.length; i++) {
    if (!(await signedBy(chain[i], chain[i + 1]))) throw refuse("certificate chain");
  }
  // The leaf is no CA and every certificate above it is one; a pathLenConstraint bounds the CAs below it.
  let constraints: { ca: boolean; pathLen: number | null }[];
  try {
    constraints = chain.map((c) => constraintsOf(c.raw));
  } catch {
    throw refuse("certificate chain");
  }
  const within = (c: { ca: boolean; pathLen: number | null }, below: number) => c.ca && (c.pathLen === null || c.pathLen >= below);
  if (constraints[0].ca || !constraints.slice(1).every((c, i) => within(c, i))) throw refuse("certificate constraints");
  const top = chain[chain.length - 1];
  // A pinned root that signed the chain's last certificate: the CAs below it are the chain's intermediates.
  let anchored = false;
  for (const pem of roots) {
    try {
      const r = certOf(pemDer(pem));
      if (fresh(r, now) && (sameBytes(r.raw, top.raw) || (within(constraintsOf(r.raw), chain.length - 1) && await signedBy(top, r)))) {
        anchored = true;
        break;
      }
    } catch { /* a root that does not parse anchors nothing */ }
  }
  if (!anchored) throw refuse("not Apple's root");
  let signing: boolean;
  try {
    signing = hasExtension(chain[0].raw, LEAF_OID) && hasExtension(chain[1].raw, INTERMEDIATE_OID);
  } catch {
    throw refuse("certificate chain");
  }
  if (!signing) throw refuse("not Apple's signing certificates");
  let ok = false;
  try {
    const key = await crypto.subtle.importKey("spki", chain[0].spki, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
    ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, signature, new TextEncoder().encode(`${parts[0]}.${parts[1]}`));
  } catch { /* a key that is not P-256, a signature of the wrong shape: refused below */ }
  if (!ok) throw refuse("signature");
  if (typeof payload !== "object" || payload === null || Array.isArray(payload)) throw new AppStoreRefused(400, "signed data is an object");
  return payload as Record<string, unknown>;
}

/** What the broker reads of Apple's JWSTransactionDecodedPayload. */
export interface Transaction {
  transactionId: string;
  originalTransactionId: string;
  bundleId: string;
  productId: string;
  environment: string;
  /** The account's uuid, set by the app at purchase (Product.PurchaseOption.appAccountToken). */
  appAccountToken: string | null;
  /** Milliseconds. */
  expiresDate: number | null;
  revocationDate: number | null;
}

export function transactionOf(payload: Record<string, unknown>): Transaction {
  const str = (v: unknown) => typeof v === "string" && v.length > 0 && v.length <= 255 ? v : null;
  const num = (v: unknown) => Number.isFinite(v) ? v as number : null;
  const transactionId = str(payload.transactionId), originalTransactionId = str(payload.originalTransactionId);
  const bundleId = str(payload.bundleId), productId = str(payload.productId), environment = str(payload.environment);
  if (!transactionId || !originalTransactionId || !bundleId || !productId || !environment) throw new AppStoreRefused(400, "the transaction is incomplete");
  const token = typeof payload.appAccountToken === "string" ? payload.appAccountToken.toLowerCase() : null;
  return {
    transactionId, originalTransactionId, bundleId, productId, environment, appAccountToken: token === null ? null : accountOf(token),
    expiresDate: num(payload.expiresDate), revocationDate: num(payload.revocationDate),
  };
}

/** The app a transaction belongs to, and its plan, or a refusal: only a bundle the operator tied to a tenant, in an
 * environment it counts, selling a product it maps to a plan. */
export function appOf(config: AppStoreConfig, tx: { bundleId: string; environment: string; productId?: string }): { app: AppStoreApp; plan: string | null } {
  const app = config.apps.find((a) => a.bundleId === tx.bundleId);
  if (!app) throw new AppStoreRefused(403, "bundle refused");
  if (!(tx.environment === "Production" || (tx.environment === "Sandbox" && app.sandbox))) throw new AppStoreRefused(403, "environment refused");
  const plan = tx.productId !== undefined && Object.hasOwn(app.products, tx.productId) ? app.products[tx.productId] : null;
  return { app, plan };
}

/** The tenant an Apple notification is for, read from its payload's bundle id and the operator's configuration, or null where it
 * names none. Apple's notification names no tenant (a player's request does), so a broker in two modes (main.ts's twoModes) asks
 * this to choose between them. Nothing here is believed: the payload's signature is not checked, and the mode chosen verifies the
 * whole notification again, refusing a bundle it does not hold. The tenant is the bundle's, as one configuration holds it, never
 * what an earlier request left behind. */
export function tenantOfNotification(config: Pick<AppStoreConfig, "apps">, body: string): string | null {
  try {
    const signed = JSON.parse(body)?.signedPayload;
    const part = typeof signed === "string" ? signed.split(".")[1] : undefined;
    if (!part) return null;
    const bundleId = JSON.parse(new TextDecoder().decode(fromBase64url(part)))?.data?.bundleId;
    return config.apps.find((a) => a.bundleId === bundleId)?.tenant ?? null;
  } catch {
    return null;
  }
}

const API = { Production: "https://api.storekit.itunes.apple.com", Sandbox: "https://api.storekit-sandbox.itunes.apple.com" } as const;
/** App Store Server API's subscription status: 1 is active; 2 expired, 3 in billing retry, 4 in grace period, 5 revoked.
 * An active subscription holds a plan, as an active or trialing Stripe one does (core.ts's entitlementOf); one in its grace period
 * (Apple keeps trying to charge a paying player, and asks the app to keep serving) holds it until the grace ends. Billing retry
 * (after the grace, or with none), expired and revoked hold nothing. */
const ACTIVE = 1, GRACE = 4;

/** The subscription's transactions as Apple holds them now, each with its status: read from the Server API with the
 * operator's key, every transaction in the answer checked as any other signed data. */
export async function statusOf(p: {
  config: AppStoreConfig; app: AppStoreApp; originalTransactionId: string; environment: "Production" | "Sandbox"; fetcher: typeof fetch; now: number;
}): Promise<(Transaction & { status: number; graceUntil: number | null })[]> {
  const iat = Math.floor(p.now / 1000);
  const token = await signEs256(p.config.key, p.config.keyId, { iss: p.config.issuerId, iat, exp: iat + 300, aud: "appstoreconnect-v1", bid: p.app.bundleId });
  let res: Response;
  try {
    res = await p.fetcher(`${API[p.environment]}/inApps/v1/subscriptions/${encodeURIComponent(p.originalTransactionId)}`, {
      headers: { authorization: `Bearer ${token}` }, redirect: "manual", signal: AbortSignal.timeout(10_000),
    });
  } catch {
    throw new AppStoreRefused(502, "the App Store is unavailable");
  }
  if (res.status !== 200) {
    await res.body?.cancel();
    console.error(`billing: App Store Server API answered ${res.status}`);
    throw new AppStoreRefused(502, "the App Store is unavailable");
  }
  const text = await readCapped(res.body, 262144, res.headers.get("content-length"));
  let doc: { data?: { lastTransactions?: { status?: unknown; signedTransactionInfo?: unknown; signedRenewalInfo?: unknown }[] }[] };
  try {
    doc = JSON.parse(text ?? "");
  } catch {
    throw new AppStoreRefused(502, "the App Store's answer is unreadable");
  }
  const out: (Transaction & { status: number; graceUntil: number | null })[] = [];
  for (const group of doc.data ?? []) {
    for (const last of group.lastTransactions ?? []) {
      let tx: Transaction, graceUntil: number | null = null;
      try {
        tx = transactionOf(await verifySigned(last.signedTransactionInfo, p.config.roots, p.now));
        // In a grace period (status 4) the renewal info, signed as any other, says when the grace ends.
        if (last.status === GRACE) {
          const grace = last.signedRenewalInfo === undefined ? null : (await verifySigned(last.signedRenewalInfo, p.config.roots, p.now)).gracePeriodExpiresDate;
          graceUntil = Number.isFinite(grace) ? grace as number : null;
        }
      } catch (e) {
        // Apple's own answer failing its signature is the channel's fault, never the player's.
        console.error(`billing: App Store Server API answer refused: ${e instanceof Error ? e.message : e}`);
        throw new AppStoreRefused(502, "the App Store's answer was refused");
      }
      if (tx.bundleId !== p.app.bundleId || tx.environment !== p.environment || !Number.isInteger(last.status)) continue;
      out.push({ ...tx, status: last.status as number, graceUntil });
    }
  }
  return out;
}

/** What the App Store holds for one account and plan, from a read of Apple: active while a transaction of the plan bought for this
 * account is in an active subscription, not revoked and not yet expired, or in its grace period (through the grace's end), to the
 * latest end. */
export function heldOf(txs: readonly (Transaction & { status: number; graceUntil?: number | null })[], app: AppStoreApp, account: string, plan: string, now: number): { active: boolean; through: number } {
  let through = 0;
  for (const tx of txs) {
    if (tx.appAccountToken !== account || app.products[tx.productId] !== plan) continue;
    if (tx.revocationDate !== null) continue;
    const end = tx.status === ACTIVE ? tx.expiresDate : tx.status === GRACE ? tx.graceUntil ?? null : null;
    if (end === null || end <= now) continue;
    through = Math.max(through, Math.floor(end / 1000));
  }
  return { active: through > 0, through };
}

/** Stripe's held entitlement and the App Store's, as one: held if either holds, to the later end. It renews only when Stripe's
 * is the one that gives that end and says so: the App Store's data here does not say a plan renews (a held App Store plan never renews). */
export function merged(a: { active: boolean; through: number; renews?: boolean }, b: { active: boolean; through: number } | null): { active: boolean; through: number; renews: boolean } {
  const stripe = a.active ? a.through : 0, apple = b?.active ? b.through : 0;
  const through = Math.max(stripe, apple);
  return { active: through > 0, through, renews: through > 0 && stripe === through && a.renews === true };
}

// How long what Apple said stays after the subscription's end: a notification arrives, or the account asks again, well
// before; past it the broker holds nothing for the account, which is what a lapsed subscription is.
const AFTER_END_MS = 90 * 86_400_000;
const keyOf = (t: string, account: string, plan: string) => `${t} ${account} ${plan}`;

export function appstore(p: { config: AppStoreConfig; store: Store; fetcher: typeof fetch; now?: () => number }) {
  const now = p.now ?? Date.now;
  return {
    config: p.config,
    now,
    /** What the App Store holds for an account's plan, as last read, or null where it has said nothing. */
    async heldBy(t: string, account: string, plan: string): Promise<{ active: boolean; through: number } | null> {
      const key = keyOf(t, account, plan);
      const values = await p.store.recallAll(`appstore held ${key}`);
      // The old aggregate has no subscription id. Use it only until the first per-subscription refresh.
      if (!values.length) {
        const legacy = await p.store.recall("appstore held", key);
        if (legacy === null) return null;
        values.push(legacy);
      }
      const through = values.reduce((end, value) => Math.max(end, JSON.parse(value).through), 0);
      return through * 1000 > now() ? { active: true, through } : { active: false, through: 0 };
    },
    /** Reads the subscription again from Apple and keeps what it holds for the account's plan. A transaction bought
     * for another account is refused: it is the account the app named at purchase that gets the plan. */
    async refresh(app: AppStoreApp, tx: Transaction, account: string, plan: string): Promise<{ active: boolean; through: number }> {
      if (tx.appAccountToken !== account) throw new AppStoreRefused(403, "the transaction is another account's");
      const at = now();
      const txs = await statusOf({
        config: p.config, app, originalTransactionId: tx.originalTransactionId, environment: tx.environment as "Production" | "Sandbox", fetcher: p.fetcher, now: at,
      });
      const key = keyOf(app.tenant, account, plan);
      // A sibling in this answer may already have been revoked by its own refresh.
      const group = txs.filter((last) => last.originalTransactionId === tx.originalTransactionId);
      const requested = heldOf(group, app, account, plan, at);
      const ttl = Math.max(0, requested.through * 1000 - at) + AFTER_END_MS;
      await p.store.remember(`appstore held ${key}`, tx.originalTransactionId, ttl, JSON.stringify({ through: requested.through }));
      await p.store.forget("appstore held", key);
      return requested;
    },
  };
}
export type AppStore = ReturnType<typeof appstore>;
