// The identity broker: one OpenID Connect provider the operator runs for
// every application, in front of the social providers whose clients the
// operator registers once. An application signs people in through it with no
// client, secret or console of its own (core.ts says how tenants stay apart).
//
// Plain HTTP: TLS is the platform's, as it is the door's. BROKER_SECRET
// derives the pairwise-subject key and the key that signs the round trip
// through a provider. Everything else it keeps between requests (its codes,
// the phone's visits, its signing keys) is in the store (store.ts), a database
// of its own when DATABASE_URL names one, so any replica answers any request;
// without one it is this process's memory, and the broker runs as one.
import { base64url, fromBase64url, jwksSource, type KeySource, randomToken, Refused, sha256url, signEs256, verifyIdToken } from "../oidc.ts";
import { doorKey, throughDoor } from "./door.ts";
import { tenantAdmitted } from "./phone.ts";
import { type Store, MemoryStore, sealedOnce, sharedKeyPair, storeFrom } from "./store.ts";
import { type AuthRequest, Codes, emailOf, esc, json, idTokenClaims, learnsMore, observed, pairwiseKey, pairwiseSubject, parseAuthorize, sectorOf, sectorsOf, profileOf, providerScope, redeem, openInBrowserBody, signInFlow, startOf, webviewOf } from "./core.ts";

// Kept where phone.ts takes them (core.ts), so the phone imports nothing of this module at run time:
// a cycle with its top-level await would never resolve, and the broker would never start.
export { esc, json };

const enc = new TextEncoder();

export interface Provider {
  name: string;
  label: string;
  authUrl: string;
  tokenUrl: string;
  issuers: readonly string[];
  keys: KeySource;
  clientId: string;
  /** The client's secret, posted to tokenUrl; absent when the airlock's door alone holds the credential. */
  clientSecret?: string;
  /** The airlock's door for the token exchange (PRONTO-268): its URL, `http://identity-broker-airlock:9998/door/google`.
   * The airlock adds the client's credential and records every exchange in its ledger. */
  door?: string;
  /** With `door`, while the flag moves it: the broker keeps its secret, and exchanges through the door
   * only the sign-ins whose tenant's flag asked for it (`askDoor`); the rest go straight to tokenUrl. */
  doorAsked?: boolean;
  /** With `doorAsked`: the tenants whose flag is asked (GOOGLE_DOOR_TENANTS, PHONE_TENANTS' syntax). Every
   * other tenant of the broker goes straight to tokenUrl, unasked: an app that has no `signin_door`, or no
   * `/ofrep/` route, would otherwise fail every sign-in. */
  doorTenants?: string[];
  /** Whether a tenant may sign in through this provider; any, when absent. The phone's tenants are
   * the operator's list, since each of its sign-ins is an SMS the operator pays for. */
  admits?: (tenant: string) => boolean;
  /** The token exchange in-process, for a provider the broker serves itself (the phone), instead
   * of a request to tokenUrl. */
  exchange?: (form: URLSearchParams) => Promise<Response>;
  /** Whether the provider refuses in-app browsers (Google's 403 disallowed_useragent): there the
   * broker's page offers the reader's own browser instead (core.ts signInFlow, PRONTO-448). */
  refusesWebviews?: boolean;
  /** The scope the provider's dialog is asked for, where it is not the OpenID one built from what the tenant asked (Facebook's, PRONTO-449). */
  scope?: string | ((asked: { profile?: boolean; email?: boolean }) => string);
  /** The tenant flag that turns this provider on, asked of the tenant when a sign-in begins: a flag that cannot be read, or is off, refuses the sign-in. */
  flag?: string;
  /** PKCE toward the provider: the leg's verifier waits in the store under its id, and the challenge goes in the dialog's URL. */
  pkce?: boolean;
  /** Who the provider says the person is, read from its token response, for a provider that gives no ID token to verify (Facebook's Graph). A Refused ends the sign-in as access_denied. */
  claims?: (exchanged: Response, ctx: { profile: boolean; email?: boolean; pn: string }) => Promise<Record<string, unknown> & { sub: string }>;
}

export function google(env: (k: string) => string | undefined): Provider | null {
  const clientId = env("GOOGLE_CLIENT_ID"), clientSecret = env("GOOGLE_CLIENT_SECRET");
  // Off by default: set (by metal.nu --airlock), the token exchange goes through the airlock's door,
  // which holds the client's credential instead of the broker.
  const door = env("GOOGLE_DOOR")?.replace(/\/$/, "");
  // While it moves (PRONTO-268): the door beside the broker's own secret, each exchange through the door
  // when its tenant's flag asked for it; the secret leaves the broker once a deploy drops this.
  const doorAsked = env("GOOGLE_DOOR_ASKED") === "1";
  if (doorAsked && !(door && clientSecret)) throw new Error("GOOGLE_DOOR_ASKED moves the broker between its client secret and the door: it needs GOOGLE_DOOR and GOOGLE_CLIENT_SECRET");
  if (door && clientSecret && !doorAsked) throw new Error("GOOGLE_DOOR and GOOGLE_CLIENT_SECRET: through the door, the airlock holds the credential and the broker none");
  const doorTenants = (env("GOOGLE_DOOR_TENANTS") ?? "").split(",").map((t) => t.trim()).filter((t) => t !== "");
  if (doorAsked && !doorTenants.length) throw new Error("GOOGLE_DOOR_ASKED needs GOOGLE_DOOR_TENANTS: the tenants whose flag signin_door is asked, the rest going straight to Google");
  if (doorTenants.length && !doorAsked) throw new Error("GOOGLE_DOOR_TENANTS is for GOOGLE_DOOR_ASKED: without it, every exchange takes the door or none does");
  if (!clientId || !(clientSecret || door)) return null;
  return {
    name: "google",
    label: "Google",
    authUrl: env("GOOGLE_AUTH_URL") || "https://accounts.google.com/o/oauth2/v2/auth",
    tokenUrl: env("GOOGLE_TOKEN_URL") || "https://oauth2.googleapis.com/token",
    issuers: ["https://accounts.google.com", "accounts.google.com"],
    keys: jwksSource(env("GOOGLE_JWKS_URL") || "https://www.googleapis.com/oauth2/v3/certs"),
    refusesWebviews: true,
    clientId,
    ...(clientSecret ? { clientSecret } : {}),
    ...(door ? { door: `${door}/door/google`, doorAsked, ...(doorAsked ? { doorTenants } : {}) } : {}),
  };
}

/** GitHub: OAuth with no ID token, so the person is read from its API. The subject is the account's numeric id, never
 * the login, which can be renamed and then taken by another person; the address is the primary one, only when verified
 * (/user's own is whatever the person made public). */
export function github(env: (k: string) => string | undefined, fetcher: typeof fetch = fetch): Provider | null {
  const clientId = env("GITHUB_CLIENT_ID"), clientSecret = env("GITHUB_CLIENT_SECRET");
  if (!clientId && !clientSecret) return null;
  if (!clientId || !clientSecret) throw new Error("GITHUB_CLIENT_ID and GITHUB_CLIENT_SECRET go together");
  const api = env("GITHUB_API_URL") || "https://api.github.com";
  return {
    name: "github",
    label: "GitHub",
    authUrl: env("GITHUB_AUTH_URL") || "https://github.com/login/oauth/authorize",
    tokenUrl: env("GITHUB_TOKEN_URL") || "https://github.com/login/oauth/access_token",
    issuers: [],
    keys: () => Promise.resolve(undefined),
    clientId,
    clientSecret,
    pkce: true,
    // The public profile needs no scope; the addresses do.
    scope: (asked) => (asked.email ? "user:email" : ""),
    claims: async (exchanged, ctx) => {
      // GitHub says no in a 200's `error`, which carries no token.
      const tokens = await exchanged.json().catch(() => ({})) as { access_token?: unknown; error?: unknown };
      if (typeof tokens.access_token !== "string") throw new Refused(`token exchange gave no access token: ${tokens.error}`);
      const get = async (path: string): Promise<unknown> => {
        let res: Response;
        try {
          res = await fetcher(`${api}${path}`, {
            headers: { accept: "application/vnd.github+json", authorization: `Bearer ${tokens.access_token}`, "user-agent": "pronto-identity" },
            signal: AbortSignal.timeout(8_000), redirect: "error",
          });
          if (res.ok) return await res.json();
        } catch (e) {
          throw new Refused(`GET ${path} did not answer (${e instanceof Error ? e.name : "error"})`);
        }
        await res.body?.cancel();
        throw new Refused(`GET ${path} answered ${res.status}`);
      };
      const user = await get("/user") as { id?: unknown; name?: unknown; avatar_url?: unknown } | null;
      if (!Number.isSafeInteger(user?.id)) throw new Refused("GET /user named no id");
      const claims: Record<string, unknown> & { sub: string } = { sub: String(user!.id), name: user!.name, picture: user!.avatar_url };
      if (ctx.email) {
        const emails = await get("/user/emails?per_page=100");
        const primary = Array.isArray(emails) ? emails.find((e) => e?.primary === true && e?.verified === true) : undefined;
        if (primary) Object.assign(claims, { email: primary.email, email_verified: true });
      }
      return claims;
    },
  };
}

/** The tenant's word on the door (its flag `signin_door`), asked at the tenant's own flagd through the
 * door its app has (`/ofrep/`, as billing's service asks it), for the tenant as the targeting key.
 * As billing's door flag: a flag that cannot be asked, or that the live document does not have
 * (FLAG_NOT_FOUND), is no answer and fails the sign-in, never picks a way. --door-asked is deployed
 * only once the tenants' push has published the flag. */
export function askedFlag(flag: string, fetcher: typeof fetch = fetch): (tenant: string, session?: string) => Promise<boolean> {
  // With a session (the door probe's caller's): the tenant's door names the account from it, so a flag on for the
  // accounts it names (a flip's tester) answers for that account. Without one, the tenant's answer for no account.
  return async (tenant, session) => {
    const res = await fetcher(`${tenant}/ofrep/v1/evaluate/flags/${encodeURIComponent(flag)}`, {
      method: "POST", headers: { "content-type": "application/json", ...(session ? { authorization: `Bearer ${session}` } : {}) },
      body: JSON.stringify({ context: { targetingKey: tenant } }), signal: AbortSignal.timeout(10_000), redirect: "error",
    });
    const answer = res.ok ? await res.json() as { value?: unknown } : (await res.body?.cancel(), null);
    if (!res.ok || typeof answer?.value !== "boolean") throw new Error(`flag ${flag}: flagd answered ${res.status}`);
    return answer.value;
  };
}

/** Google's token exchange through the airlock's door: the code's own key, so one sign-in is one
 * ledger row however often it is made again, and no credential in the body, which the airlock adds as
 * client_secret_basic. The sink's answer comes back as the response it was. */
async function exchangeThroughDoor(door: string, form: URLSearchParams, fetcher: typeof fetch = fetch): Promise<Response> {
  const body = new URLSearchParams(form);
  body.delete("client_secret");
  const { status, body: answer } = await throughDoor(door, {
    key: await doorKey("code", form.get("code") ?? ""), method: "POST", path: "/token", body: `${body}`, contentType: "application/x-www-form-urlencoded",
  }, fetcher);
  return typeof answer === "string" ? new Response(answer, { status }) : Response.json(answer, { status });
}

export async function hmacKey(secret: string, label: string): Promise<CryptoKey> {
  const root = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const derived = new Uint8Array(await crypto.subtle.sign("HMAC", root, enc.encode(label)));
  return crypto.subtle.importKey("raw", derived, { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);
}

// The round trip through a provider: the tenant's request, sealed under the
// broker's key so the provider's callback cannot be handed someone else's.
export async function seal(key: CryptoKey, claims: Record<string, unknown>): Promise<string> {
  const body = base64url(enc.encode(JSON.stringify(claims)));
  return `${body}.${base64url(new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(body))))}`;
}
export async function unseal(key: CryptoKey, token: unknown): Promise<Record<string, unknown> | null> {
  if (typeof token !== "string") return null;
  const [body, sig] = token.split(".");
  if (!body || !sig) return null;
  try {
    if (!(await crypto.subtle.verify("HMAC", key, fromBase64url(sig), enc.encode(body)))) return null;
    const claims = JSON.parse(new TextDecoder().decode(fromBase64url(body)));
    return typeof claims.exp === "number" && claims.exp > Date.now() / 1000 ? claims : null;
  } catch {
    return null;
  }
}

const PAGE_CSP = "default-src 'none'; style-src 'unsafe-inline'; form-action 'none'; frame-ancestors 'none'; base-uri 'none'";

export function page(title: string, body: string, status = 200): Response {
  return new Response(`<!doctype html>
<html lang="en">
<head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${esc(title)}</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;font:17px/1.5 system-ui,sans-serif;background:#fafaf7;color:#1d1b20}
main{max-width:28rem;padding:2rem 1.5rem}h1{font-size:1.5rem;margin:0 0 .75rem}.origin{font-weight:700;word-break:break-all}
a.go{display:inline-flex;align-items:center;min-height:48px;padding:0 20px;border-radius:12px;background:#1f4f9e;color:#fff;font-weight:700;text-decoration:none}
.err{color:#a3331f;font-weight:600}small{color:#5a4d6e}@media (prefers-color-scheme:dark){body{background:#141316;color:#ece7ef}small{color:#b8adc6}.err{color:#f0a06b}}</style></head>
<body><main>${body}</main></body></html>
`, { status, headers: { "content-type": "text/html; charset=utf-8", "content-security-policy": PAGE_CSP, "cache-control": "no-store", "referrer-policy": "no-referrer" } });
}

export function back(redirectUri: string, params: Record<string, string>): Response {
  const url = new URL(redirectUri);
  for (const [k, v] of Object.entries(params)) url.searchParams.set(k, v);
  return new Response(null, { status: 302, headers: { location: url.toString(), "cache-control": "no-store", "referrer-policy": "no-referrer" } });
}

export async function broker(p: {
  issuer: string;
  secret: string;
  providers: Provider[];
  /** Where the codes and the signing key live (store.ts); a replica of the same store answers for any other. Default: this process's memory. */
  store?: Store;
  /** Each moved tenant's sector, the origin its subjects were made under (core.ts sectorsOf). */
  sectors?: ReadonlyMap<string, string>;
  /** Routes served beside the broker's own: the phone's (phone.ts). */
  extra?: (req: Request, url: URL) => Promise<Response> | null;
  /** Whether a tenant's flag sends its sign-ins through the airlock's door, for a provider with `doorAsked`. */
  askDoor?: (tenant: string, session?: string) => Promise<boolean>;
  /** The fetch that reaches the door (tests'). */
  fetcher?: typeof fetch;
  /** The door probe's spacing, per tenant (tests'). */
  probeEveryMs?: number;
  now?: () => number;
}) {
  if (p.secret.length < 32) throw new Error("BROKER_SECRET is at least 32 characters");
  const issuer = p.issuer.replace(/\/$/, "");
  const providers = new Map(p.providers.map((x) => [x.name, x]));
  const pairwise = await pairwiseKey(p.secret);
  const stateKey = await hmacKey(p.secret, "broker round trip");
  const store = p.store ?? new MemoryStore();
  const codes = new Codes(store);
  const sectors = p.sectors ?? new Map<string, string>();
  // The ID-token key is the store's, so every replica signs with, and serves at /jwks, the same one.
  const { privateKey: signingKey, jwk: publicJwk } = await sharedKeyPair(store, "id-token-es256", "ES256");
  const callback = (provider: string) => `${issuer}/callback/${provider}`;
  // A provider's own flag, asked through the tenant's door as the airlock's is (askedFlag), one asker per flag name.
  const flagAskers = new Map<string, ReturnType<typeof askedFlag>>();
  const askFlag = (flag: string) => flagAskers.get(flag) ?? (flagAskers.set(flag, askedFlag(flag, p.fetcher)), flagAskers.get(flag)!);

  async function authorize(url: URL, ua: string | null): Promise<Response> {
    const parsed = parseAuthorize(url.searchParams, [...providers.keys()]);
    if (!parsed.ok) {
      if (parsed.redirect) return back(parsed.redirect, { error: parsed.error, state: url.searchParams.get("state") ?? "" });
      return page("Sign-in refused", `<h1>This sign-in can't continue</h1><p class="err">${esc(parsed.error)}</p>`, 400);
    }
    const r = parsed.request;
    const provider = providers.get(r.provider)!;
    if (provider.admits && !provider.admits(r.tenant)) return back(r.redirectUri, { error: "unauthorized_client", state: r.state });
    // A provider with its own flag (Facebook's): asked of the tenant first, and a flag that is off, missing or unreadable sends no one to the provider.
    if (provider.flag !== undefined) {
      let on: boolean;
      try { on = await askFlag(provider.flag)(r.tenant); } catch (e) {
        console.error(`sign-in for ${r.tenant}: ${(e as Error).message}`);
        return page("Sign-in unavailable", `<h1>This sign-in can't continue right now</h1><p class="err">Try again in a moment.</p>`, 503);
      }
      if (!on) return back(r.redirectUri, { error: "unauthorized_client", state: r.state });
    }
    // Asked once, here: a sign-in goes the way its tenant's flag said when it began, whatever the flag does meanwhile.
    let door = false;
    if (provider.door !== undefined && provider.doorAsked === true && p.askDoor && tenantAdmitted(provider.doorTenants ?? [], r.tenant)) {
      try { door = await p.askDoor(r.tenant); } catch (e) {
        console.error(`sign-in for ${r.tenant}: ${(e as Error).message}`);
        return page("Sign-in unavailable", `<h1>This sign-in can't continue right now</h1><p class="err">Try again in a moment.</p>`, 503);
      }
    }
    const host = new URL(r.tenant).host;
    // A webview the provider refuses: the reader's own browser, where the sign-in starts again (PRONTO-448).
    const webview = webviewOf(ua);
    if (webview && signInFlow(ua, provider) === "open-in-browser") {
      return page(`Open ${host} in your browser`, openInBrowserBody({ host, label: provider.label, url: startOf(r.tenant, provider.name), webview }));
    }
    const leg = await seal(stateKey, { r, pn: randomToken(16), door, exp: Math.floor(Date.now() / 1000) + 600 });
    return page(`Sign in to ${host}`, `<h1>Sign in to <span class="origin">${esc(host)}</span></h1>
<p>You'll continue with ${esc(provider.label)}. Only <span class="origin">${esc(r.tenant)}</span> learns that it's you, and it can't tell you apart in any other app.${r.email ? ` ${esc(learnsMore(r))}` : ""}</p>
<p><a class="go" href="${esc(`${issuer}/authorize/continue?leg=${encodeURIComponent(leg)}`)}">Continue with ${esc(provider.label)}</a></p>
<p><small>If you didn't start this from ${esc(host)}, close this page.</small></p>`);
  }

  // The door probe (PRONTO-268): a flip's tester proves the door before its flag reaches everyone. A sign-in asks
  // its tenant's flag for no account (the broker knows none when it begins), so a flag on for the testers alone
  // never sends a real sign-in through the door; this asks it for the caller's own session at the tenant's door,
  // and where it is on, exchanges a code that no one was given through the door. Google answers invalid_grant
  // when the client authenticated, i.e. the airlock added the credential, and invalid_client when it did not.
  // Read-only: the code is refused, no sign-in happens, and each probe is one ledger row. One per tenant every
  // probeEveryMs.
  const probeEvery = p.probeEveryMs ?? 5_000;
  const now = p.now ?? (() => Date.now());
  // Per replica: a probe is a read-only check a flip's tester makes, so a replica's own spacing is enough.
  const probed = new Map<string, number>();
  async function probe(req: Request): Promise<Response> {
    const tenant = (await req.json().catch(() => null) as { tenant?: unknown } | null)?.tenant;
    const session = req.headers.get("authorization")?.match(/^Bearer ([A-Za-z0-9._~+/=-]{1,4096})$/)?.[1];
    if (typeof tenant !== "string" || !/^https?:\/\/[^/]+$/.test(tenant)) return json(400, { error: "tenant: an origin" });
    if (!session) return json(401, { error: "a session of the tenant's: Authorization: Bearer <token>" });
    const provider = [...providers.values()].find((x) => x.door !== undefined);
    const listed = provider && (provider.doorAsked !== true || tenantAdmitted(provider.doorTenants ?? [], tenant));
    if (!provider || !listed || (provider.admits && !provider.admits(tenant))) return json(404, { error: "no door for this tenant" });
    const last = probed.get(tenant) ?? -Infinity;
    if (now() - last < probeEvery) return json(429, { error: "a probe for this tenant ran just now" });
    probed.set(tenant, now());
    if (provider.doorAsked === true) {
      if (!p.askDoor) return json(404, { error: "no door for this tenant" });
      let on: boolean;
      try { on = await p.askDoor(tenant, session); } catch (e) {
        console.error(`door probe for ${tenant}: ${(e as Error).message}`);
        return json(503, { error: "the tenant's flag did not answer" });
      }
      if (!on) return json(409, { door: "off", error: "the tenant's flag does not send this session's sign-ins through the door" });
    }
    const form = new URLSearchParams({ grant_type: "authorization_code", code: `door-probe-${randomToken(16)}`, client_id: provider.clientId, redirect_uri: callback(provider.name) });
    let status: number, answer: { error?: unknown } | null;
    try {
      const res = await exchangeThroughDoor(provider.door!, form, p.fetcher);
      status = res.status;
      answer = await res.json().catch(() => null);
    } catch (e) {
      console.error(`door probe for ${tenant}: ${e instanceof Error ? e.message : e}`);
      return json(502, { door: "unanswered", error: "the door did not answer" });
    }
    const error = typeof answer?.error === "string" ? answer.error : null;
    console.log(`door probe for ${tenant}: ${provider.name} answered ${status} ${error ?? ""}`);
    return error === "invalid_grant"
      ? json(200, { door: "credential", sink: { status, error } })
      : json(502, { door: "refused", sink: { status, error } });
  }

  async function proceed(url: URL): Promise<Response> {
    const leg = await unseal(stateKey, url.searchParams.get("leg"));
    if (!leg) return page("Sign-in expired", `<h1>This sign-in expired</h1><p>Go back to the app and start again.</p>`, 400);
    const r = leg.r as AuthRequest;
    const provider = providers.get(r.provider)!;
    const to = new URL(provider.authUrl);
    const dialog: Record<string, string> = {
      client_id: provider.clientId, redirect_uri: callback(provider.name), response_type: "code",
      scope: typeof provider.scope === "function" ? provider.scope(r) : provider.scope ?? providerScope(r), state: url.searchParams.get("leg")!,
      // An OpenID provider is given the nonce its ID token must carry, and the account chooser; a Graph one has neither.
      ...(provider.claims ? {} : { nonce: leg.pn as string, prompt: "select_account" }),
    };
    if (provider.pkce) {
      const verifier = randomToken(32);
      await store.put("pkce", `${provider.name}:${leg.pn as string}`, verifier, 600_000);
      dialog.code_challenge = await sha256url(verifier);
      dialog.code_challenge_method = "S256";
    }
    to.search = new URLSearchParams(dialog).toString();
    return new Response(null, { status: 302, headers: { location: to.toString(), "cache-control": "no-store" } });
  }

  async function arrive(name: string, url: URL): Promise<Response> {
    const provider = providers.get(name);
    const leg = await unseal(stateKey, url.searchParams.get("state"));
    if (!provider || !leg || (leg.r as AuthRequest).provider !== name) {
      return page("Sign-in refused", `<h1>This sign-in can't continue</h1><p>Go back to the app and start again.</p>`, 400);
    }
    const r = leg.r as AuthRequest;
    // The list is static: a tenant taken off it stops its legs at once (the flag was asked once, when the sign-in began).
    if (provider.admits && !provider.admits(r.tenant)) return back(r.redirectUri, { error: "unauthorized_client", state: r.state });
    // Each refusal says why on the broker's log: the app is told only access_denied.
    if (url.searchParams.get("error")) {
      console.error(`broker: ${name} refused: ${url.searchParams.get("error")}`);
      return back(r.redirectUri, { error: "access_denied", state: r.state });
    }
    const form = new URLSearchParams({
      grant_type: "authorization_code", code: url.searchParams.get("code") ?? "", client_id: provider.clientId,
      ...(provider.clientSecret ? { client_secret: provider.clientSecret } : {}), redirect_uri: callback(provider.name),
    });
    if (provider.pkce) {
      // The verifier of this very leg, once: a callback replayed, or one whose verifier has expired, is refused.
      const verifier = await store.take<string>("pkce", `${name}:${leg.pn as string}`);
      if (verifier === undefined) {
        console.error(`broker: ${name}'s callback has no verifier waiting (replayed or expired)`);
        return back(r.redirectUri, { error: "access_denied", state: r.state });
      }
      form.set("code_verifier", verifier);
    }
    const viaDoor = provider.door !== undefined && (!provider.doorAsked || leg.door === true);
    const exchanged = provider.exchange ? await provider.exchange(form) : viaDoor ? await exchangeThroughDoor(provider.door!, form, p.fetcher).catch((e) => {
      // The door could not answer (its ledger holds the attempt): the sign-in fails as a refused exchange does.
      console.error(`broker: ${name}'s door: ${e instanceof Error ? e.message : e}`);
      return new Response("door", { status: 502 });
    }) : await fetch(provider.tokenUrl, {
      method: "POST", headers: { accept: "application/json", "content-type": "application/x-www-form-urlencoded" }, body: form,
      // A provider read through Graph (no ID token) is held to a timeout and no redirect: the secret and the verifier go to one address only.
      ...(provider.claims ? { signal: AbortSignal.timeout(8_000), redirect: "error" as const } : {}),
    }).catch((e) => {
      if (!provider.claims) throw e;
      console.error(`broker: ${name}'s token exchange did not answer (${e instanceof Error ? e.name : "error"})`);
      return new Response("unanswered", { status: 502 });
    });
    if (!exchanged.ok) {
      console.error(`broker: ${name}'s token exchange answered ${exchanged.status}: ${await exchanged.text()}`);
      return back(r.redirectUri, { error: "access_denied", state: r.state });
    }
    let claims: Record<string, unknown> & { sub: string };
    try {
      if (provider.claims) claims = await provider.claims(exchanged, { profile: r.profile === true, email: r.email === true, pn: leg.pn as string });
      else {
        const { id_token } = await exchanged.json();
        claims = await verifyIdToken(String(id_token ?? ""), {
          alg: "RS256", issuers: provider.issuers, audience: provider.clientId, nonce: leg.pn as string, keys: provider.keys,
        });
      }
    } catch (e) {
      if (!(e instanceof Refused)) throw e;
      console.error(`broker: ${name}'s id token refused: ${e.message}`);
      return back(r.redirectUri, { error: "access_denied", state: r.state });
    }
    // Under the tenant's sector: an app that moved address keeps its people's subjects (sectorsOf).
    const sub = await pairwiseSubject(pairwise, sectorOf(sectors, r.tenant), provider.name, claims.sub);
    // The name and picture, and the verified e-mail, only to a tenant that asked for them, which the
    // provider then showed the person.
    const code = await codes.issue({
      tenant: r.tenant, redirectUri: r.redirectUri, challenge: r.challenge, nonce: r.nonce, sub, provider: provider.name,
      ...(r.profile ? profileOf(claims) : {}), ...(r.email ? emailOf(claims) : {}),
    });
    return back(r.redirectUri, { code, state: r.state });
  }

  async function token(req: Request): Promise<Response> {
    const form = new URLSearchParams(await req.text());
    const out = await redeem(codes, form);
    if (!out.ok) return json(400, { error: out.error });
    const id_token = await signEs256(signingKey, publicJwk.kid!, idTokenClaims({ issuer, grant: out.grant }));
    return json(200, { id_token, token_type: "Bearer", expires_in: 300 });
  }

  const discovery = {
    issuer,
    authorization_endpoint: `${issuer}/authorize`,
    token_endpoint: `${issuer}/token`,
    jwks_uri: `${issuer}/jwks`,
    response_types_supported: ["code"],
    subject_types_supported: ["pairwise"],
    id_token_signing_alg_values_supported: ["ES256"],
    code_challenge_methods_supported: ["S256"],
    token_endpoint_auth_methods_supported: ["none"],
    scopes_supported: ["openid", "profile", "email"],
    providers: [...providers.values()].map((x) => ({ name: x.name, label: x.label })),
  };

  return observed(async function handler(req: Request): Promise<Response> {
    const url = new URL(req.url);
    const path = url.pathname;
    try {
      const extra = p.extra?.(req, url);
      if (extra) return await extra;
      if (req.method === "GET" && path === "/.well-known/openid-configuration") return json(200, discovery);
      if (req.method === "GET" && path === "/jwks") return json(200, { keys: [publicJwk] });
      if (req.method === "GET" && path === "/authorize") return await authorize(url, req.headers.get("user-agent"));
      if (req.method === "GET" && path === "/authorize/continue") return await proceed(url);
      if (req.method === "GET" && path.startsWith("/callback/")) return await arrive(path.slice("/callback/".length), url);
      if (req.method === "POST" && path === "/token") return await token(req);
      if (req.method === "POST" && path === "/probe/door") return await probe(req);
      if (req.method === "GET" && path === "/health") return json(200, { ok: true });
      return json(404, { error: "not found" });
    } catch (e) {
      console.error(e);
      return json(500, { error: "internal error" });
    }
  });
}

if (import.meta.main) {
  const env = (k: string) => Deno.env.get(k);
  const issuer = env("BROKER_ISSUER");
  const secret = env("BROKER_SECRET");
  if (!issuer || !secret) throw new Error("BROKER_ISSUER and BROKER_SECRET are required");
  const providers = [google(env), github(env)].filter((x): x is Provider => x !== null);
  // The phone, where the operator configured it (phone.ts): its page and token endpoint beside the broker's own.
  const { phoneConfig, phoneUpstream } = await import("./phone.ts");
  const phoneCfg = phoneConfig(env, issuer);
  // Its keys and secrets are sealed under BROKER_SECRET in the store (sealedOnce).
  const store = await sealedOnce(await storeFrom(env), secret);
  const phone = phoneCfg ? await phoneUpstream(issuer, phoneCfg, { secret, store }) : null;
  if (phone) providers.push(phone.provider);
  // Facebook, where the operator configured it (facebook.ts): behind a flag each tenant turns on.
  const { facebook, facebookConfig } = await import("./facebook.ts");
  const facebookCfg = facebookConfig(env);
  if (facebookCfg) providers.push(facebook(facebookCfg));
  // Meta's callbacks (deauthorize, data deletion) and the status page its deletion answer links to, beside the phone's routes.
  const { facebookRoutes } = await import("./facebook.ts");
  const facebookRoute = facebookCfg ? facebookRoutes(facebookCfg, { issuer, secret, store, pairwise: await pairwiseKey(secret), sectors: sectorsOf(env("BROKER_SECTORS")) }) : null;
  if (providers.length === 0) throw new Error("no provider is configured: GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET, or PHONE_PROJECT, or PHONE_OTP=broker, or FACEBOOK_APP_ID, or GITHUB_CLIENT_ID");
  Deno.serve({ port: Number(env("PORT") ?? 28443) }, await broker({
    issuer, secret, providers, store, sectors: sectorsOf(env("BROKER_SECTORS")), extra: (req, url) => phone?.handle(req, url) ?? facebookRoute?.(req, url) ?? null, askDoor: askedFlag(env("GOOGLE_DOOR_FLAG") || "signin_door"),
  }));
}
