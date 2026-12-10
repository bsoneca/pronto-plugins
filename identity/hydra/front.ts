// The identity broker with Ory Hydra as its OpenID Connect provider: Hydra
// issues, signs and redeems every code and ID token, and this front keeps
// what Hydra leaves to a login app — the leg through a social provider and the
// subject a tenant may know — on the broker's one address, so the issuer, the
// provider's registered redirect and every application's settings stay as
// the broker's were.
//
// The front answers Hydra's login and consent steps and the provider's
// callback, and passes Hydra's public routes through. Hydra's admin API is
// never public: the front alone reaches it.
//
// A tenant is still registered by nobody: the first /oauth2/auth for an https
// origin naming its own callback registers that origin as a public client of
// Hydra, its client id the origin and its redirects its callbacks, one per
// provider (core.ts). Hydra then holds the tenant to them. The subject is the
// broker's pairwise one, under the same secret, so a person keeps the subject
// each application already linked.
import { Refused, randomToken, sha256url, verifyIdToken } from "../oidc.ts";
import { callbackOf, emailOf, observed, learnsMore, openInBrowserBody, pairwiseKey, pairwiseSubject, profileOf, providerScope, sectorOf, sectorsOf, signInFlow, startOf, tenantOf, webviewOf } from "../broker/core.ts";
import { askedFlag, esc, google, hmacKey, json, page, type Provider, seal, unseal } from "../broker/main.ts";
import { fakeGoogle } from "./fake.ts";
import { phoneConfig, phoneUpstream } from "../broker/phone.ts";

export interface Hydra {
  /** Hydra's public API, as the front reaches it. */
  public: string;
  /** Hydra's admin API, never exposed. */
  admin: string;
}

// The routes of Hydra's public API a tenant or a browser uses; nothing else
// of Hydra is reachable through the front.
const PASSED = /^\/(\.well-known\/(openid-configuration|jwks\.json)|oauth2\/(auth|token|fallbacks\/[a-z]+))$/;

const go = (to: string) => new Response(null, { status: 302, headers: { location: to, "cache-control": "no-store", "referrer-policy": "no-referrer" } });

export async function front(p: {
  issuer: string;
  secret: string;
  providers: Provider[];
  hydra: Hydra;
  fetcher?: typeof fetch;
  /** Routes served beside the broker's own: a stand-in provider's (fake.ts). */
  extra?: (req: Request, url: URL) => Promise<Response> | null;
  /** Each moved tenant's sector, as the broker's (core.ts sectorsOf). */
  sectors?: ReadonlyMap<string, string>;
}) {
  if (p.secret.length < 32) throw new Error("BROKER_SECRET is at least 32 characters");
  const fetcher = p.fetcher ?? fetch;
  const issuer = p.issuer.replace(/\/$/, "");
  const providers = new Map(p.providers.map((x) => [x.name, x]));
  const pairwise = await pairwiseKey(p.secret);
  const sectors = p.sectors ?? new Map<string, string>();
  const stateKey = await hmacKey(p.secret, "hydra login round trip");
  const callback = (provider: string) => `${issuer}/callback/${provider}`;
  const verifiers = new Map<string, string>();

  async function admin(method: string, path: string, body?: unknown): Promise<Response> {
    return await fetcher(`${p.hydra.admin}/admin${path}`, {
      method,
      headers: body === undefined ? {} : { "content-type": "application/json" },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  }
  async function adminJson(method: string, path: string, body?: unknown): Promise<Record<string, unknown>> {
    const res = await admin(method, path, body);
    if (!res.ok) throw new Error(`hydra ${method} ${path.split("?")[0]}: ${res.status} ${await res.text()}`);
    return await res.json();
  }

  // The tenant as Hydra's client: its origin, public, PKCE-bound, its one
  // redirect per provider the broker offers.
  async function register(tenant: string): Promise<void> {
    const client = {
      client_id: tenant,
      client_name: new URL(tenant).host,
      redirect_uris: [...providers.keys()].map((name) => callbackOf(tenant, name)).sort(),
      token_endpoint_auth_method: "none",
      grant_types: ["authorization_code"],
      response_types: ["code"],
      scope: "openid profile email",
    };
    const path = `/clients/${encodeURIComponent(tenant)}`;
    let held = await admin("GET", path);
    if (held.status === 404) {
      await held.body?.cancel();
      const made = await admin("POST", "/clients", client);
      if (made.ok) return void await made.body?.cancel();
      // Two first sign-ins at once both find no client: the second's 409 means the first registered it.
      if (made.status !== 409) throw new Error(`hydra POST /clients: ${made.status} ${await made.text()}`);
      await made.body?.cancel();
      held = await admin("GET", path);
    }
    if (!held.ok) throw new Error(`hydra GET client: ${held.status}`);
    const was = await held.json();
    if (JSON.stringify([...(was.redirect_uris ?? [])].sort()) !== JSON.stringify(client.redirect_uris) || was.scope !== client.scope) await adminJson("PUT", path, client);
  }

  async function pass(req: Request, url: URL): Promise<Response> {
    const headers = new Headers(req.headers);
    headers.delete("host");
    const res = await fetcher(`${p.hydra.public}${url.pathname}${url.search}`, {
      method: req.method,
      headers,
      body: req.method === "GET" || req.method === "HEAD" ? undefined : await req.arrayBuffer(),
      redirect: "manual",
    });
    return new Response(res.body, { status: res.status, headers: res.headers });
  }

  async function authorize(req: Request, url: URL): Promise<Response> {
    // Only an origin asking for its own callback is registered; anything else
    // reaches Hydra as it came, and Hydra refuses a client it does not hold
    // without redirecting.
    const tenant = tenantOf(url.searchParams.get("client_id"));
    const provider = url.searchParams.get("provider") ?? "";
    if (tenant && providers.has(provider) && url.searchParams.get("redirect_uri") === callbackOf(tenant, provider)) await register(tenant);
    return await pass(req, url);
  }

  async function login(url: URL, ua: string | null): Promise<Response> {
    const challenge = url.searchParams.get("login_challenge") ?? "";
    const r = await adminJson("GET", `/oauth2/auth/requests/login?login_challenge=${encodeURIComponent(challenge)}`);
    const tenant = (r.client as { client_id: string }).client_id;
    const name = new URL(r.request_url as string).searchParams.get("provider") ?? "";
    const provider = providers.get(name);
    if (!provider) {
      const { redirect_to } = await adminJson("PUT", `/oauth2/auth/requests/login/reject?login_challenge=${encodeURIComponent(challenge)}`, {
        error: "invalid_request", error_description: `provider is not one of ${[...providers.keys()].join(", ")}`,
      });
      return go(redirect_to as string);
    }
    // A provider that admits only some tenants (the phone: each sign-in an SMS the operator pays for).
    if (provider.admits && !provider.admits(tenant)) {
      const { redirect_to } = await adminJson("PUT", `/oauth2/auth/requests/login/reject?login_challenge=${encodeURIComponent(challenge)}`, {
        error: "unauthorized_client", error_description: `${name} is not offered to ${tenant}`,
      });
      return go(redirect_to as string);
    }
    // A provider with its own flag (Facebook's): asked of the tenant first; off, missing or unreadable, no one is sent to it (broker/main.ts authorize).
    if (provider.flag !== undefined) {
      let on = false;
      try { on = await askedFlag(provider.flag, fetcher)(tenant); } catch (e) { console.error(`sign-in for ${tenant}: ${(e as Error).message}`); }
      if (!on) {
        const { redirect_to } = await adminJson("PUT", `/oauth2/auth/requests/login/reject?login_challenge=${encodeURIComponent(challenge)}`, {
          error: "unauthorized_client", error_description: `${name} is not on for ${tenant}`,
        });
        return go(redirect_to as string);
      }
    }
    // Whether the tenant asked for the person's name and picture, which only then the provider is asked for.
    const asked = (r.requested_scope as string[]) ?? [];
    const sp = asked.includes("profile");
    // And whether it asked for the person's e-mail, which likewise only then the provider is asked for.
    const se = asked.includes("email");
    const host = new URL(tenant).host;
    // A webview the provider refuses: the reader's own browser, where the sign-in starts again (PRONTO-448).
    const webview = webviewOf(ua);
    if (webview && signInFlow(ua, provider) === "open-in-browser") {
      return page(`Open ${host} in your browser`, openInBrowserBody({ host, label: provider.label, url: startOf(tenant, name), webview }));
    }
    const leg = await seal(stateKey, { c: challenge, t: tenant, p: name, sp, se, pn: randomToken(16), exp: Math.floor(Date.now() / 1000) + 600 });
    return page(`Sign in to ${host}`, `<h1>Sign in to <span class="origin">${esc(host)}</span></h1>
<p>You'll continue with ${esc(provider.label)}. Only <span class="origin">${esc(tenant)}</span> learns that it's you, and it can't tell you apart in any other app.${se ? ` ${esc(learnsMore({ profile: sp, email: se }))}` : ""}</p>
<p><a class="go" href="${esc(`${issuer}/login/continue?leg=${encodeURIComponent(leg)}`)}">Continue with ${esc(provider.label)}</a></p>
<p><small>If you didn't start this from ${esc(host)}, close this page.</small></p>`);
  }

  async function proceed(url: URL): Promise<Response> {
    const leg = await unseal(stateKey, url.searchParams.get("leg"));
    if (!leg) return page("Sign-in expired", `<h1>This sign-in expired</h1><p>Go back to the app and start again.</p>`, 400);
    const provider = providers.get(leg.p as string)!;
    const to = new URL(provider.authUrl);
    const dialog: Record<string, string> = {
      client_id: provider.clientId, redirect_uri: callback(provider.name), response_type: "code",
      scope: typeof provider.scope === "string" ? provider.scope : providerScope({ profile: leg.sp === true, email: leg.se === true }), state: url.searchParams.get("leg")!,
      ...(provider.claims ? {} : { nonce: leg.pn as string, prompt: "select_account" }),
    };
    if (provider.pkce) {
      // PKCE toward the provider, as the broker's: the verifier waits under the leg's id, here in this process (the local front is one).
      const verifier = randomToken(32);
      verifiers.set(`${provider.name}:${leg.pn as string}`, verifier);
      dialog.code_challenge = await sha256url(verifier);
      dialog.code_challenge_method = "S256";
    }
    to.search = new URLSearchParams(dialog).toString();
    return go(to.toString());
  }

  async function arrive(name: string, url: URL): Promise<Response> {
    const provider = providers.get(name);
    const leg = await unseal(stateKey, url.searchParams.get("state"));
    if (!provider || !leg || leg.p !== name) {
      return page("Sign-in refused", `<h1>This sign-in can't continue</h1><p>Go back to the app and start again.</p>`, 400);
    }
    const challenge = encodeURIComponent(leg.c as string);
    // Each refusal says why on the broker's log: the app is told only access_denied.
    const refuse = async (why: string) => {
      console.error(`broker: ${why}`);
      const { redirect_to } = await adminJson("PUT", `/oauth2/auth/requests/login/reject?login_challenge=${challenge}`, { error: "access_denied" });
      return go(redirect_to as string);
    };
    if (url.searchParams.get("error")) return await refuse(`${name} refused: ${url.searchParams.get("error")}`);
    const form = new URLSearchParams({
      grant_type: "authorization_code", code: url.searchParams.get("code") ?? "", client_id: provider.clientId,
      ...(provider.clientSecret ? { client_secret: provider.clientSecret } : {}), redirect_uri: callback(provider.name),
    });
    if (provider.pkce) {
      const verifier = verifiers.get(`${name}:${leg.pn as string}`);
      verifiers.delete(`${name}:${leg.pn as string}`);
      if (verifier === undefined) return await refuse(`${name}'s callback has no verifier waiting`);
      form.set("code_verifier", verifier);
    }
    const exchanged = provider.exchange ? await provider.exchange(form) : await fetcher(provider.tokenUrl, {
      method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, body: form,
    });
    if (!exchanged.ok) return await refuse(`${name}'s token exchange answered ${exchanged.status}: ${await exchanged.text()}`);
    let claims: Record<string, unknown> & { sub: string };
    try {
      if (provider.claims) claims = await provider.claims(exchanged, { profile: leg.sp === true, pn: leg.pn as string });
      else {
        const { id_token } = await exchanged.json();
        claims = await verifyIdToken(String(id_token ?? ""), {
          alg: "RS256", issuers: provider.issuers, audience: provider.clientId, nonce: leg.pn as string, keys: provider.keys,
        });
      }
    } catch (e) {
      if (!(e instanceof Refused)) throw e;
      return await refuse(`${name}'s id token refused: ${e.message}`);
    }
    // Hydra holds the challenge to the tenant it was issued for, so the subject
    // is derived for that tenant and no other.
    const sub = await pairwiseSubject(pairwise, sectorOf(sectors, leg.t as string), provider.name, claims.sub);
    const { redirect_to } = await adminJson("PUT", `/oauth2/auth/requests/login/accept?login_challenge=${challenge}`, {
      subject: sub, remember: false, context: { idp: provider.name, ...(leg.sp ? profileOf(claims) : {}), ...(leg.se ? emailOf(claims) : {}) },
    });
    return go(redirect_to as string);
  }

  // Consent is the page the reader already saw: a subject, and the name and
  // picture, and the verified e-mail, where the tenant asked for them and the
  // provider showed the person so, for the tenant that asked, granted without
  // a second question.
  async function consent(url: URL): Promise<Response> {
    const challenge = encodeURIComponent(url.searchParams.get("consent_challenge") ?? "");
    const r = await adminJson("GET", `/oauth2/auth/requests/consent?consent_challenge=${challenge}`);
    const context = (r.context as { idp?: string; name?: string; picture?: string; email?: string } | null) ?? {};
    const granted = ((r.requested_scope as string[]) ?? []).filter((s) => s === "openid" || s === "profile" || s === "email");
    const profile = granted.includes("profile") ? profileOf(context) : {};
    // The context holds an e-mail only where the provider verified it (arrive).
    const email = granted.includes("email") ? emailOf({ ...context, email_verified: typeof context.email === "string" }) : {};
    const { redirect_to } = await adminJson("PUT", `/oauth2/auth/requests/consent/accept?consent_challenge=${challenge}`, {
      grant_scope: granted,
      grant_access_token_audience: [],
      remember: false,
      session: { id_token: context.idp ? { idp: context.idp, ...profile, ...(email.email ? { email: email.email, email_verified: true } : {}) } : {} },
    });
    return go(redirect_to as string);
  }

  return observed(async function handler(req: Request): Promise<Response> {
    const url = new URL(req.url);
    const path = url.pathname;
    try {
      const extra = p.extra?.(req, url);
      if (extra) return await extra;
      if (req.method === "GET" && path === "/oauth2/auth") return await authorize(req, url);
      if (PASSED.test(path)) return await pass(req, url);
      if (req.method === "GET" && path === "/login") return await login(url, req.headers.get("user-agent"));
      if (req.method === "GET" && path === "/login/continue") return await proceed(url);
      if (req.method === "GET" && path === "/consent") return await consent(url);
      if (req.method === "GET" && path.startsWith("/callback/")) return await arrive(path.slice("/callback/".length), url);
      if (req.method === "GET" && path === "/health") {
        // Hydra not yet listening is not ready, not an error.
        const ok = await fetcher(`${p.hydra.public}/health/ready`).then(async (r) => (await r.body?.cancel(), r.ok), () => false);
        return json(ok ? 200 : 503, { ok });
      }
      return json(404, { error: "not found" });
    } catch (e) {
      console.error(e);
      return json(500, { error: "internal error" });
    }
  }, (l) => console.log(l), ["/login", "/oauth2/auth"]);
}

if (import.meta.main) {
  const env = (k: string) => Deno.env.get(k);
  const issuer = env("BROKER_ISSUER");
  const secret = env("BROKER_SECRET");
  if (!issuer || !secret) throw new Error("BROKER_ISSUER and BROKER_SECRET are required");
  const providers = [google(env)].filter((x): x is Provider => x !== null);
  // The stand-in for Google, asked for by name and only on the developer's
  // own machine: a broker anyone else reaches never signs in a test person.
  const routes: ((req: Request, url: URL) => Promise<Response> | null)[] = [];
  if (providers.length === 0 && env("BROKER_FAKE_GOOGLE") === "1") {
    if (new URL(issuer).hostname !== "localhost") throw new Error(`BROKER_FAKE_GOOGLE is for a localhost broker, not ${issuer}`);
    const fake = await fakeGoogle(issuer);
    providers.push(fake.provider);
    routes.push(fake.handle);
    console.error("broker: no Google client, so it signs in test people (hydra/fake.ts)");
  }
  // The stand-in for Facebook, as for Google: asked for by name, only on the developer's own machine (hydra/fake_facebook.ts).
  if (env("BROKER_FAKE_FACEBOOK") === "1") {
    if (new URL(issuer).hostname !== "localhost") throw new Error(`BROKER_FAKE_FACEBOOK is for a localhost broker, not ${issuer}`);
    const { fakeFacebook } = await import("./fake_facebook.ts");
    const fake = fakeFacebook(issuer);
    providers.push(fake.provider);
    routes.push(fake.handle);
    console.error("broker: Facebook signs in test people (hydra/fake_facebook.ts)");
  }
  // The phone, where the launch configured it (broker/phone.ts), against the Firebase Auth emulator
  // on a developer's machine (PHONE_EMULATOR) or the operator's project.
  const phoneCfg = phoneConfig(env, issuer);
  if (phoneCfg) {
    const phone = await phoneUpstream(issuer, phoneCfg, { secret });
    providers.push(phone.provider);
    routes.push(phone.handle);
  }
  if (providers.length === 0) throw new Error("no provider is configured: GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET, or PHONE_PROJECT, or PHONE_OTP=broker");
  const extra = (req: Request, url: URL) => routes.reduce<Promise<Response> | null>((got, r) => got ?? r(req, url), null);
  const hydra = { public: env("HYDRA_PUBLIC") ?? "http://127.0.0.1:28453", admin: env("HYDRA_ADMIN") ?? "http://127.0.0.1:28455" };
  Deno.serve({ port: Number(env("PORT") ?? 28443) }, await front({ issuer, secret, providers, hydra, extra, sectors: sectorsOf(env("BROKER_SECTORS")) }));
}
