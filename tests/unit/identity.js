// pronto-identity's installer (bin/pronto-identity) on a stand-in app in a folder of its own: what
// it says, and its exit, before it writes anything; and the brokers' sign-in end to end, against a
// stand-in Google this module signs for, measured by what the provider was asked and what the
// tenant's ID token says.
import { base64url, fromBase64url, randomToken, sha256url } from '../../identity/oidc.ts';
import { broker } from '../../identity/broker/main.ts';
import { front } from '../../identity/hydra/front.ts';
import { fakeGoogle } from '../../identity/hydra/fake.ts';
import { acceptedPhone, messageText, normalizeE164, phoneConfig, phoneUpstream, sendCode } from '../../identity/broker/phone.ts';
import { CODE_TTL_MS, MAX_TRIES, PHONE_SPEC } from '../../identity/broker/otp.ts';
import { MemoryStore } from '../../identity/broker/store.ts';

import { ROUTES, SCOPE } from '../../identity/keys/route.ts';

const bin = new URL('../../bin/pronto-identity', import.meta.url).pathname;

/** The installer's run on an app named `package shop`, with `args`; `signin` its identity_signin.cue
 * from an earlier run, where it has one. */
export async function installed(args = [], signin = null) {
  const dir = await Deno.makeTempDir({ prefix: 'pronto-identity-' });
  await Deno.writeTextFile(`${dir}/program.cue`, 'package shop\n');
  if (signin !== null) await Deno.writeTextFile(`${dir}/identity_signin.cue`, signin);
  const out = await new Deno.Command('sh', { args: [bin, dir, ...args], stdout: 'piped', stderr: 'piped' }).output();
  const files = [];
  for await (const e of Deno.readDir(dir)) files.push(e.name);
  const written = files.includes('identity_signin.cue') ? await Deno.readTextFile(`${dir}/identity_signin.cue`) : '';
  await Deno.remove(dir, { recursive: true });
  return { exit: out.code, said: new TextDecoder().decode(out.stderr), files: files.sort(), scope: /client: "origin", scope: "([a-z ]*)"/.exec(written)?.[1] ?? null, signin: written };
}

// A stand-in Google: one RSA key, and the claims each code it answers carries beside the nonce
// the broker sent.
const enc = new TextEncoder();
const googleKey = await crypto.subtle.generateKey(
  { name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['sign', 'verify']);
const googleJwk = { ...(await crypto.subtle.exportKey('jwk', googleKey.publicKey)), kid: 'g1' };
const TENANT = 'https://app.example.com';
const CALLBACK = `${TENANT}/auth/oidc/google/callback`;

async function googleToken(claims, nonce) {
  const head = base64url(enc.encode(JSON.stringify({ alg: 'RS256', kid: 'g1' })));
  const now = Math.floor(Date.now() / 1000);
  const body = base64url(enc.encode(JSON.stringify({ iss: 'https://accounts.google.com', aud: 'op-client', sub: 'person-1', nonce, ...claims, iat: now, exp: now + 300 })));
  const sig = new Uint8Array(await crypto.subtle.sign('RSASSA-PKCS1-v1_5', googleKey.privateKey, enc.encode(`${head}.${body}`)));
  return `${head}.${body}.${base64url(sig)}`;
}
const google = (tokenUrl) => ({
  name: 'google', label: 'Google', authUrl: 'https://google.example/auth', tokenUrl, issuers: ['https://accounts.google.com'],
  keys: (kid) => Promise.resolve(kid === 'g1' ? googleJwk : undefined), clientId: 'op-client', clientSecret: 'op-secret',
});
const claimsOf = (jwt) => JSON.parse(new TextDecoder().decode(fromBase64url(jwt.split('.')[1])));
// What a tenant learns of the person: the claims beyond the protocol's own.
const learned = (c) => Object.fromEntries(Object.entries(c).filter(([k]) => ['name', 'picture', 'email', 'email_verified'].includes(k)));
const linkOf = (html, path) => new URL([...html.matchAll(/href="([^"]+)"/g)].map((m) => m[1].replaceAll('&#38;', '&')).find((h) => h.includes(path)));
const sayOf = (html) => /<p>You'll continue[^]*?<\/p>/.exec(html)?.[0].replace(/<[^>]+>/g, '') ?? '';

/** The production broker (broker/main.ts) signing a person in for a tenant asking `scope`, Google
 * answering `claims`: the scope Google was asked for, what the broker's page says, and what the
 * tenant's ID token tells it of the person. */
export async function brokered(scope, claims = {}) {
  const tokens = new Map();
  const server = Deno.serve({ hostname: '127.0.0.1', port: 0, onListen() {} }, async (req) => {
    const code = new URLSearchParams(await req.text()).get('code');
    return Response.json({ id_token: tokens.get(code) });
  });
  try {
    const issuer = 'https://id.example.com';
    const handle = await broker({ issuer, secret: 's'.repeat(40), providers: [google(`http://127.0.0.1:${server.addr.port}/token`)] });
    const verifier = randomToken(32);
    const q = new URLSearchParams({ client_id: TENANT, provider: 'google', redirect_uri: CALLBACK, state: 'S1', response_type: 'code', scope, code_challenge: await sha256url(verifier), code_challenge_method: 'S256', nonce: 'N1' });
    const page = await (await handle(new Request(`${issuer}/authorize?${q}`))).text();
    const toGoogle = new URL((await handle(new Request(linkOf(page, '/authorize/continue')))).headers.get('location'));
    tokens.set('G1', await googleToken(claims, toGoogle.searchParams.get('nonce')));
    const back = new URL((await handle(new Request(`${issuer}/callback/google?code=G1&state=${encodeURIComponent(toGoogle.searchParams.get('state'))}`))).headers.get('location'));
    const form = new URLSearchParams({ grant_type: 'authorization_code', code: back.searchParams.get('code') ?? '', client_id: TENANT, redirect_uri: CALLBACK, code_verifier: verifier });
    const { id_token } = await (await handle(new Request(`${issuer}/token`, { method: 'POST', body: form }))).json();
    const discovery = await (await handle(new Request(`${issuer}/.well-known/openid-configuration`))).json();
    return { asked: toGoogle.searchParams.get('scope'), says: sayOf(page), learned: learned(claimsOf(id_token)), scopes: discovery.scopes_supported };
  } finally {
    await server.shutdown();
  }
}

/** The local broker (hydra/front.ts) signing a person in for a tenant asking `scope`, Google
 * answering `claims`, over a stand-in for Hydra's admin API: the scope Google was asked for, what
 * the page says, the scope consent grants, the claims it puts in the ID token and the scope the
 * tenant's client is registered with. */
export async function hydraBrokered(scope, claims = {}) {
  const issuer = 'http://localhost:19000';
  const asked = scope.split(' ');
  let context = null, consented = null, registered = null, nonce = '';
  const fetcher = async (input, init = {}) => {
    const url = new URL(String(input));
    if (url.pathname === '/token') return Response.json({ id_token: await googleToken(claims, nonce) });
    const body = init.body ? JSON.parse(String(init.body)) : undefined;
    const method = init.method ?? 'GET';
    if (url.pathname.startsWith('/admin/clients')) {
      if (method === 'GET') return new Response('{}', { status: 404 });
      registered = body;
      return Response.json(body);
    }
    if (url.pathname === '/admin/oauth2/auth/requests/login') {
      return Response.json({ client: { client_id: TENANT }, request_url: `${issuer}/oauth2/auth?provider=google`, requested_scope: asked });
    }
    if (url.pathname === '/admin/oauth2/auth/requests/login/accept') { context = body.context; return Response.json({ redirect_to: `${issuer}/consent?consent_challenge=K1` }); }
    if (url.pathname === '/admin/oauth2/auth/requests/consent') return Response.json({ context, requested_scope: asked });
    if (url.pathname === '/admin/oauth2/auth/requests/consent/accept') { consented = body; return Response.json({ redirect_to: CALLBACK }); }
    if (url.pathname === '/oauth2/auth') return new Response(null, { status: 302, headers: { location: `${issuer}/login?login_challenge=C1` } });
    return new Response('not found', { status: 404 });
  };
  const handle = await front({ issuer, secret: 's'.repeat(40), providers: [google('http://google.example/token')], hydra: { public: 'http://hydra', admin: 'http://hydra' }, fetcher });
  await handle(new Request(`${issuer}/oauth2/auth?${new URLSearchParams({ client_id: TENANT, provider: 'google', redirect_uri: CALLBACK })}`));
  const page = await (await handle(new Request(`${issuer}/login?login_challenge=C1`))).text();
  const toGoogle = new URL((await handle(new Request(linkOf(page, '/login/continue')))).headers.get('location'));
  nonce = toGoogle.searchParams.get('nonce');
  await handle(new Request(`${issuer}/callback/google?code=G1&state=${encodeURIComponent(toGoogle.searchParams.get('state'))}`));
  await handle(new Request(`${issuer}/consent?consent_challenge=K1`));
  return { asked: toGoogle.searchParams.get('scope'), says: sayOf(page), granted: consented?.grant_scope, learned: learned(consented?.session?.id_token ?? {}), registered: registered?.scope };
}

/** The local broker (hydra/front.ts) registering a tenant that another sign-in registered a moment
 * before: Hydra finds no client, refuses the POST as a duplicate (409), then holds the client. What
 * the tenant's /oauth2/auth is answered, and how many POSTs and PUTs the front sent. */
export async function hydraRegisterRace() {
  const issuer = 'http://localhost:19000';
  let gets = 0, posted = 0, put = 0;
  const held = { client_id: TENANT, redirect_uris: [CALLBACK], scope: 'openid profile email' };
  const fetcher = (input, init = {}) => {
    const url = new URL(String(input));
    const method = init.method ?? 'GET';
    if (url.pathname === `/admin/clients/${encodeURIComponent(TENANT)}` && method === 'GET') return ++gets === 1 ? new Response('{}', { status: 404 }) : Response.json(held);
    if (url.pathname === '/admin/clients' && method === 'POST') { posted++; return new Response('{"error":"exists"}', { status: 409 }); }
    if (url.pathname.startsWith('/admin/clients/') && method === 'PUT') { put++; return Response.json(held); }
    if (url.pathname === '/oauth2/auth') return new Response(null, { status: 302, headers: { location: `${issuer}/login?login_challenge=C1` } });
    return new Response('not found', { status: 404 });
  };
  const handle = await front({ issuer, secret: 's'.repeat(40), providers: [google('http://google.example/token')], hydra: { public: 'http://hydra', admin: 'http://hydra' }, fetcher });
  const res = await handle(new Request(`${issuer}/oauth2/auth?${new URLSearchParams({ client_id: TENANT, provider: 'google', redirect_uri: CALLBACK })}`));
  return { status: res.status, posted, put };
}

/** The stand-in for Google (hydra/fake.ts) asked for `scope`, signing in `who`: what its ID token
 * says of the person. */
export async function fakeAnswers(scope, who = 'tester') {
  const out = await fakeSignsIn(scope, who);
  return out.learned;
}

/** The stand-in for Google asked for `scope`, approving `who` (one its page lists, or any other
 * the scenario names): the approval's status, the people its page lists, and what the ID token
 * says of the person. */
export async function fakeSignsIn(scope, who) {
  const fake = await fakeGoogle('http://localhost:19000');
  const at = (u, init) => fake.handle(new Request(u, init), new URL(u));
  const q = new URLSearchParams({ client_id: 'fake-google-client', redirect_uri: 'http://localhost:19000/callback/google', state: 'S1', nonce: 'N1', scope });
  const page = await (await at(`http://localhost:19000/fake/google/auth?${q}`)).text();
  const listed = [...page.matchAll(/Continue as ([^<]+)</g)].map((m) => m[1]);
  const approve = linkOf(page, 'who=tester');
  approve.searchParams.set('who', who);
  const res = await at(approve.toString());
  if (res.status !== 302) return { status: res.status, listed, learned: {} };
  const back = new URL(res.headers.get('location'));
  const form = new URLSearchParams({ code: back.searchParams.get('code'), client_id: 'fake-google-client', client_secret: 'fake-google-secret', redirect_uri: 'http://localhost:19000/callback/google' });
  const { id_token } = await (await at('http://localhost:19000/fake/google/token', { method: 'POST', body: form })).json();
  return { status: res.status, listed, learned: learned(claimsOf(id_token)) };
}

// The phone (broker/phone.ts): a stand-in for Firebase's signing key, and the settings a broker
// offering the phone is started with.
const firebaseKey = await crypto.subtle.generateKey(
  { name: 'RSASSA-PKCS1-v1_5', modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: 'SHA-256' }, true, ['sign', 'verify']);
const firebaseJwk = { ...(await crypto.subtle.exportKey('jwk', firebaseKey.publicKey)), kid: 'f1' };
const PHONE_ENV = {
  PHONE_PROJECT: 'brawl-chess', PHONE_API_KEY: 'AIza-public', PHONE_APP_ID: '1:1:web:1',
  PHONE_ADMIT: 'https://app.example.com/rental/phone/admit', PHONE_TENANTS: 'https://app.example.com,https://localhost:*',
};

/** A Firebase ID token for a phone sign-in on `project`, as Firebase signs it (RS256, its key `f1`),
 * `over` replacing or adding claims; `unsigned` makes it the emulator's (alg none). */
async function firebaseToken(over = {}, unsigned = false, project = 'brawl-chess') {
  const now = Math.floor(Date.now() / 1000);
  const claims = { iss: `https://securetoken.google.com/${project}`, aud: project, sub: 'fb-uid-1', auth_time: now, iat: now, exp: now + 3600, phone_number: '+5511912345678', firebase: { sign_in_provider: 'phone' }, ...over };
  const body = base64url(enc.encode(JSON.stringify(claims)));
  if (unsigned) return `${base64url(enc.encode(JSON.stringify({ alg: 'none', typ: 'JWT' })))}.${body}.`;
  const head = base64url(enc.encode(JSON.stringify({ alg: 'RS256', kid: 'f1' })));
  const sig = new Uint8Array(await crypto.subtle.sign('RSASSA-PKCS1-v1_5', firebaseKey.privateKey, enc.encode(`${head}.${body}`)));
  return `${head}.${body}.${base64url(sig)}`;
}

/** The phone's settings from an environment (`over` on PHONE_ENV, a null value removing one), for a
 * broker at `issuer`: what phoneConfig makes of them. */
export function phoneSettings(over = {}, issuer = 'https://id.example.com') {
  const env = { ...PHONE_ENV, ...over };
  return phoneConfig((k) => env[k] ?? undefined, issuer);
}

/** The production broker (broker/main.ts) signing a person in by phone for `tenant`, Firebase's
 * token made with `over` (`unsigned` for the emulator's): the phone page's language, title, CSP and
 * whether it names a number; the page's answer to the token; and what the tenant's ID token says,
 * with whether its subject is the Firebase user's. `env` changes the broker's phone settings. */
export async function phoneBrokered(p = {}) {
  const { tenant = TENANT, over = {}, unsigned = false, lang = 'pt-BR,pt;q=0.9', env = {}, issuer = 'https://id.example.com', project = 'brawl-chess' } = p;
  const cfg = phoneSettings(env, issuer);
  const phone = await phoneUpstream(issuer, cfg, { keys: (kid) => Promise.resolve(kid === 'f1' ? firebaseJwk : undefined) });
  const handle = await broker({ issuer, secret: 's'.repeat(40), providers: [phone.provider], extra: phone.handle });
  const callback = `${tenant}/auth/oidc/phone/callback`;
  const verifier = randomToken(32);
  const q = new URLSearchParams({ client_id: tenant, provider: 'phone', redirect_uri: callback, state: 'S1', response_type: 'code', scope: 'openid profile', code_challenge: await sha256url(verifier), code_challenge_method: 'S256', nonce: 'N1' });
  const first = await handle(new Request(`${issuer}/authorize?${q}`));
  if (first.status === 302) return { refused: new URL(first.headers.get('location')).searchParams.get('error') };
  const consent = await first.text();
  const toPhone = new URL((await handle(new Request(linkOf(consent, '/authorize/continue')))).headers.get('location'));
  const pageRes = await handle(new Request(toPhone, { headers: { 'accept-language': lang } }));
  const page = await pageRes.text();
  const config = JSON.parse(/<script type="application\/json" id="phone-config">([^<]*)<\/script>/.exec(page)[1]);
  const approved = await handle(new Request(`${issuer}/phone/approve`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ id: config.id, token: await firebaseToken(over, unsigned, project) }) }));
  const answer = await approved.json();
  const out = {
    says: sayOf(consent), lang: /<html lang="([^"]+)"/.exec(page)[1], title: config.strings.title, csp: pageRes.headers.get('content-security-policy'), referrer: pageRes.headers.get('referrer-policy'),
    asks: /id="phone-number"/.test(page) && /data-e164/.test(page), admit: config.admit, emulator: config.emulator, approved: approved.status, error: answer.error ?? null,
  };
  if (!answer.to) return out;
  const back = new URL((await handle(new Request(answer.to))).headers.get('location'));
  const form = new URLSearchParams({ grant_type: 'authorization_code', code: back.searchParams.get('code') ?? '', client_id: tenant, redirect_uri: callback, code_verifier: verifier });
  const { id_token } = await (await handle(new Request(`${issuer}/token`, { method: 'POST', body: form }))).json();
  const c = claimsOf(id_token);
  return { ...out, provider: c.provider ?? c.idp ?? null, sub: c.sub, firebaseSub: c.sub === 'fb-uid-1', aud: c.aud, claims: Object.keys(c).sort(), hasNumber: JSON.stringify(c).includes('912345678') };
}

/** The phone page's send (broker/phone.ts sendCode) against an `emulator` or not, whose first
 * `failures` sends fail (with Firebase's `code`, or none, as a dropped request has none): whether a
 * code went, how many sends were made, and the lines it logged. */
export async function sendTries(emulator, failures, code = '') {
  let tries = 0;
  const lines = [];
  const send = () => {
    tries++;
    if (tries > failures) return Promise.resolve('sent');
    return Promise.reject(Object.assign(new Error('request dropped'), code ? { code } : {}));
  };
  const sent = await sendCode(send, emulator, (l) => lines.push(l)).then(() => true, () => false);
  return { sent, tries, lines };
}

/** The phone page's script as the broker serves it (/phone/page.js): whether it carries sendCode and
 * sends through it, on the emulator only when the config names one. */
export async function pageSends() {
  const cfg = phoneSettings({}, 'https://id.example.com');
  const phone = await phoneUpstream('https://id.example.com', cfg);
  const handle = await broker({ issuer: 'https://id.example.com', secret: 's'.repeat(40), providers: [phone.provider], extra: phone.handle });
  const js = await (await handle(new Request('https://id.example.com/phone/page.js'))).text();
  return {
    defines: js.startsWith('async function sendCode('),
    sendsThrough: /sendCode\(\(\) => \{ freshVerifier\(\); return auth\.signInWithPhoneNumber\(firebase, e164, verifier\); \}, !!config\.emulator,/.test(js),
    sendsOtherwise: (js.match(/signInWithPhoneNumber\(/g) ?? []).length,
    // The SDK's load is started once and a send waits for it, before the gate is asked.
    startedOnce: (js.match(/(?<!function )\bstart\(\)/g) ?? []).length === 1 && /const started = start\(\);/.test(js),
    sendWaits: /async function ask\(\) \{[^}]*try \{ await started; \} catch \{ return t\.down; \}[\s\S]*?fetch\(config\.admit/.test(js),
  };
}

/** The store local.sh starts the local broker's Hydra on: in memory, or a SQLite file whose writers
 * wait for each other (busy timeout, WAL, the write lock taken as a transaction begins), migrated
 * before Hydra serves. */
export async function hydraLocalStore() {
  const sh = await Deno.readTextFile(new URL('../../identity/hydra/local.sh', import.meta.url));
  const dsn = /DSN="([^"]+)"/.exec(sh)?.[1] ?? '';
  return {
    memory: /DSN=memory/.test(sh),
    file: dsn.startsWith('sqlite://$(mktemp -d)/'),
    waits: ['_busy_timeout=15000', '_journal_mode=WAL', '_txlock=immediate'].every((p) => dsn.includes(p)),
    migratedFirst: sh.indexOf('hydra migrate sql -e --yes') > -1 && sh.indexOf('hydra migrate sql -e --yes') < sh.indexOf('hydra serve all'),
  };
}

/** The local broker on Hydra (hydra/front.ts) asked to sign `tenant` in by phone: how Hydra's login
 * is answered (accepted, or rejected with its error). */
export async function hydraPhoneLogin(tenant) {
  const issuer = 'http://localhost:19000';
  let rejected = null;
  const fetcher = (input, init = {}) => Promise.resolve((() => {
    const url = new URL(String(input));
    if (url.pathname === '/admin/oauth2/auth/requests/login') {
      return Response.json({ client: { client_id: tenant }, request_url: `${issuer}/oauth2/auth?provider=phone`, requested_scope: ['openid'] });
    }
    if (url.pathname === '/admin/oauth2/auth/requests/login/reject') { rejected = JSON.parse(String(init.body)).error; return Response.json({ redirect_to: `${tenant}/auth/oidc/phone/callback?error=${rejected}` }); }
    return new Response('not found', { status: 404 });
  })());
  const cfg = phoneSettings({}, issuer);
  const phone = await phoneUpstream(issuer, cfg);
  const handle = await front({ issuer, secret: 's'.repeat(40), providers: [phone.provider], hydra: { public: 'http://hydra', admin: 'http://hydra' }, fetcher, extra: phone.handle });
  const res = await handle(new Request(`${issuer}/login?login_challenge=C1`));
  return { status: res.status, rejected };
}

/** The production broker started as Cloud Run starts it (`deno run broker/main.ts`), with Google and,
 * unless `phone` is false, the phone configured: the providers its discovery names once it answers,
 * or what it said if it never did. */
export async function started(phone = true, { main = new URL('../../identity/broker/main.ts', import.meta.url).pathname, within = 10000 } = {}) {
  // PORT=0: the broker asks the system for a port, and says which in its own "Listening on" line (Deno.serve's), read here.
  // A number drawn at random from a range could be taken by another process before the broker binds it.
  const env = { PORT: '0', BROKER_ISSUER: 'https://id.example.com', BROKER_SECRET: 'a-secret-of-thirty-two-characters!', GOOGLE_CLIENT_ID: 'op-client', GOOGLE_CLIENT_SECRET: 'op-secret', ...(phone ? PHONE_ENV : {}) };
  const child = new Deno.Command(Deno.execPath(), { args: ['run', '--no-config', '--allow-net', '--allow-env', main], env, stdout: 'null', stderr: 'piped' }).spawn();
  try {
    // The line comes once the broker is built and serving; a broker that exits first ends its stderr, and one that neither prints it nor
    // exits is given `within` ms (the old loop's 10 s) and killed below: never answered.
    const port = await listeningPort(child.stderr, within);
    if (port === null) return { never: 'answered' };
    const r = await fetch(`http://127.0.0.1:${port}/.well-known/openid-configuration`).catch(() => null);
    if (r?.ok) return (await r.json()).providers.map((p) => p.name);
    await r?.body?.cancel();
    return { never: 'answered' };
  } finally {
    child.kill();
    await child.stderr.cancel();
    await child.status;
  }
}

/** The port in Deno.serve's "Listening on http://<host>:<port>/" line of a child's stderr, or null when the stream ends without one or `within` ms pass. */
async function listeningPort(stderr, within) {
  const reader = stderr.getReader();
  const timer = setTimeout(() => reader.cancel().catch(() => {}), within);
  const dec = new TextDecoder();
  let seen = '';
  try {
    for (;;) {
      const { value, done } = await reader.read();
      if (done) return null;
      seen += dec.decode(value, { stream: true });
      const m = /Listening on https?:\/\/[^\s:]+:(\d+)/.exec(seen);
      if (m) return Number(m[1]);
    }
  } finally {
    clearTimeout(timer);
    reader.releaseLock();
  }
}

/** `started` for a program that neither prints its "Listening on" line nor exits, given `within` ms: what it answered, and whether its child is gone. */
export async function silent(within) {
  const dir = await Deno.makeTempDir();
  try {
    const main = `${dir}/silent.ts`;
    await Deno.writeTextFile(main, 'console.log(Deno.pid);\nsetInterval(() => {}, 1000);\n');
    return await started(false, { main, within });
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

// The phone with the broker issuing the codes (PHONE_OTP=broker, broker/otp.ts): a stand-in sender
// that texts nothing, and a gate this module answers for.
const OTP_ENV = {
  PHONE_OTP: 'broker', PHONE_SMS: 'standin', PHONE_SMS_GATE: 'https://app.example.com/rental/phone/sms-gate',
  PHONE_ADMIT: 'https://app.example.com/rental/phone/admit', PHONE_TENANTS: 'https://app.example.com,https://localhost:*',
};

/** The phone's settings in broker mode (`over` on OTP_ENV, a null removing one), for a broker at `issuer`. */
export function otpSettings(over = {}, issuer = 'http://localhost:19000') {
  const env = { ...OTP_ENV, ...over };
  const cfg = phoneConfig((k) => env[k] ?? undefined, issuer);
  return { otp: cfg.otp, sms: cfg.sms, smsGate: cfg.smsGate, project: cfg.project, hasSender: Object.keys(cfg.senders).length > 0, channels: Object.keys(cfg.senders), resendSeconds: cfg.resendSeconds };
}

/** A sign-in by phone with the broker's own codes, as the page drives it: `ops` in order, each
 * ['send'], ['approve', code | 'right'], ['advance', ms] or ['codes'] (what the stand-in's reader
 * route says). The gate answers `gate` (a status; 0 is no answer), the sender is the stand-in, or
 * `sender` 'capture' (keeps the SMS text) or 'fails'. Returns each op's status and error, the
 * subject the tenant ended with, and what the gate was sent. */
export async function otpFlow(p = {}) {
  const { env = {}, gate = 200, ops = [['send'], ['approve', 'right']], phone = '+5511912345678', tenant = TENANT, issuer = 'http://localhost:19000', lang = 'pt-BR,pt;q=0.9', sender = 'standin', secret = 'a-secret-of-thirty-two-characters!' } = p;
  let clock = Date.now();
  const gateCalls = [];
  const fetcher = (url, init) => {
    gateCalls.push({ url: String(url), type: init.headers['content-type'], jwt: String(init.body) });
    return gate === 0 ? Promise.reject(new TypeError('network')) : Promise.resolve(new Response(gate === 204 ? null : '{}', { status: gate }));
  };
  const cfg = phoneConfig((k) => ({ ...OTP_ENV, ...env })[k] ?? undefined, issuer);
  const texts = [];
  // `only`: the channels the broker has senders for (a deployment with an SMS provider alone has just sms); the stand-in serves both.
  const channels = p.only ?? ['whatsapp', 'sms'];
  const sent = [];
  const via = (make) => { const have = {}; for (const c of channels) have[c] = make(c); cfg.senders = have; };
  if (sender === 'capture') via((channel) => ({ channel, send: (_to, m) => { texts.push(messageText(m)); sent.push(channel); return Promise.resolve(); } }));
  if (sender === 'fails') via((channel) => ({ channel, send: () => Promise.reject(new Error('provider down')) }));
  if (sender === 'standin' && p.only) { const all = cfg.senders; cfg.senders = Object.fromEntries(Object.entries(all).filter(([c]) => p.only.includes(c))); }
  // Everything the broker puts to or asks of its store, as text, so a case can look for the number in it.
  const seen = [];
  const inner = new MemoryStore(() => clock);
  const store = new Proxy(inner, { get: (t, k) => typeof t[k] === 'function' ? (...a) => { seen.push(JSON.stringify(a)); return t[k](...a); } : t[k] });
  const up = await phoneUpstream(issuer, cfg, { secret, now: () => clock, fetcher, store });
  const handle = await broker({ issuer, secret, providers: [up.provider], extra: up.handle });
  const callback = `${tenant}/auth/oidc/phone/callback`;
  const verifier = randomToken(32);
  const q = new URLSearchParams({ client_id: tenant, provider: 'phone', redirect_uri: callback, state: 'S1', response_type: 'code', scope: 'openid', code_challenge: await sha256url(verifier), code_challenge_method: 'S256', nonce: 'N1' });
  const consent = await (await handle(new Request(`${issuer}/authorize?${q}`))).text();
  const toPhone = new URL((await handle(new Request(linkOf(consent, '/authorize/continue')))).headers.get('location'));
  const pageRes = await handle(new Request(toPhone, { headers: { 'accept-language': lang } }));
  const page = await pageRes.text();
  const config = JSON.parse(/<script type="application\/json" id="phone-config">([^<]*)<\/script>/.exec(page)[1]);
  const post = (path, body) => handle(new Request(`${issuer}/phone/${path}`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) }));
  // The number as the broker read it (its answer to the first send): the stand-in keeps the code under that one.
  let read164 = phone;
  const readCode = async () => {
    if (sender === 'capture') return /\b[0-9]{6}\b/.exec(texts.at(-1) ?? '')?.[0] ?? '';
    const res = await handle(new Request(`${issuer}/phone/fake/codes?phone=${encodeURIComponent(read164)}`));
    return res.ok ? (await res.json()).code : '';
  };
  const log = [];
  let sub = null;
  for (const [op, arg] of ops) {
    if (op === 'advance') { clock += arg; continue; }
    if (op === 'codes') {
      const res = await handle(new Request(`${issuer}/phone/fake/codes?phone=${encodeURIComponent(phone)}`));
      const said = await res.json();
      log.push({ op, status: res.status, shape: Object.keys(said).join(), ...(res.ok ? { channel: said.channel } : {}) });
      continue;
    }
    const asked = op === 'send' ? { id: config.id, phone, ...(typeof arg === 'object' && arg !== null ? arg : {}) } : null;
    const res = op === 'send' ? await post('send', asked) : await post('approve', { id: config.id, phone: p.approvePhone ?? phone, code: arg === 'right' ? await readCode() : arg });
    const out = await res.json();
    if (op === 'send' && res.ok) read164 = out.phone;
    log.push({ op, status: res.status, error: out.error ?? null, ...(op === 'send' && res.ok ? { channel: out.channel, phone: out.phone } : {}) });
    if (op === 'approve' && out.to) {
      const back = new URL((await handle(new Request(out.to))).headers.get('location'));
      const form = new URLSearchParams({ grant_type: 'authorization_code', code: back.searchParams.get('code') ?? '', client_id: tenant, redirect_uri: callback, code_verifier: verifier });
      sub = claimsOf((await (await handle(new Request(`${issuer}/token`, { method: 'POST', body: form }))).json()).id_token).sub;
    }
  }
  let gateJwt = null;
  if (gateCalls.length > 0) {
    const jwt = gateCalls[0].jwt;
    const [h, b, s] = jwt.split('.');
    const jwk = (await (await handle(new Request(`${issuer}/phone/jwks`))).json()).keys.find((k) => k.kid === JSON.parse(new TextDecoder().decode(fromBase64url(h))).kid);
    const key = await crypto.subtle.importKey('jwk', { kty: jwk.kty, n: jwk.n, e: jwk.e, alg: 'RS256', ext: true }, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
    const c = claimsOf(jwt);
    gateJwt = { signed: await crypto.subtle.verify('RSASSA-PKCS1-v1_5', key, fromBase64url(s), new TextEncoder().encode(`${h}.${b}`)), claims: Object.keys(c).sort(), iss: c.iss, aud: c.aud, event: c.event, phone: c.phone_number, ttl: c.exp - c.iat, url: gateCalls[0].url, type: gateCalls[0].type };
  }
  return {
    log, sub, sent, holdsNumber: seen.some((t) => t.includes(phone.slice(1)) || t.includes(phone.slice(3))), gateCalls: gateCalls.length, gateJwt, texts: texts.map((t) => ({ text: t.replace(/[0-9]{6}/, 'CODE'), length: t.length })),
    csp: pageRes.headers.get('content-security-policy'), config: Object.keys(config).sort(), firebaseInPage: /gstatic|firebase|recaptcha/i.test(page),
    hasRecaptchaBox: page.includes('id="recaptcha"'), script: await (await handle(new Request(`${issuer}/phone/page.js`))).text().then((js) => ({ firebase: /firebase|gstatic|recaptcha/i.test(js), sends: js.includes("'/send'"), approves: js.includes('code }') })),
  };
}

/** The prove step (PHONE_PROVE_TENANTS) as the page drives it: `ops` in order, each ['page'], ['js'],
 * ['send', return origin], ['check', code | 'right'] or ['advance', ms]. The gate answers `gate`, the
 * stand-in sender keeps the code. Returns each op's status and error, the token it ended with (its
 * claims and whether the key at /phone/jwks verifies it), the gate's calls and the page's facts. */
export async function proveFlow(p = {}) {
  const { env = { PHONE_PROVE_TENANTS: 'https://app.example.com' }, gate = 200, ops = [['send', TENANT], ['check', 'right']], phone = '+5511912345678', issuer = 'http://localhost:19000', secret = 'a-secret-of-thirty-two-characters!' } = p;
  let clock = Date.now();
  let gateCalls = 0;
  const fetcher = () => { gateCalls++; return Promise.resolve(new Response(null, { status: gate })); };
  const cfg = phoneConfig((k) => ({ ...OTP_ENV, ...env })[k] ?? undefined, issuer);
  const up = await phoneUpstream(issuer, cfg, { secret, now: () => clock, fetcher });
  const handle = await broker({ issuer, secret, providers: [up.provider], extra: up.handle });
  const post = (path, body) => handle(new Request(`${issuer}/phone/prove/${path}`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(body) }));
  const log = [];
  let visit = '', token = null, page = null, js = null;
  for (const [op, arg] of ops) {
    if (op === 'advance') { clock += arg; continue; }
    if (op === 'page') {
      const res = await handle(new Request(`${issuer}/phone/prove`, { headers: { 'accept-language': 'pt-BR' } }));
      const body = await res.text();
      page = { status: res.status, csp: res.headers.get('content-security-policy'), title: /<title>([^<]*)/.exec(body)?.[1] ?? null };
      log.push({ op, status: res.status });
      continue;
    }
    if (op === 'js') {
      const res = await handle(new Request(`${issuer}/phone/prove.js`));
      const body = await res.text();
      js = { status: res.status, google: /gstatic|google|firebase|recaptcha/i.test(body), cleansAddress: body.includes('history.replaceState'), leaves: body.includes('location.replace') };
      log.push({ op, status: res.status });
      continue;
    }
    if (op === 'send') {
      const res = await post('send', { phone, return_origin: Array.isArray(arg) ? arg[0] : arg, ...(Array.isArray(arg) ? arg[1] : {}) });
      const out = await res.json();
      if (out.visit) visit = out.visit;
      log.push({ op, status: res.status, error: out.error ?? null, ...(res.ok ? { channel: out.channel } : {}) });
      continue;
    }
    const code = arg === 'right' ? ((await (await handle(new Request(`${issuer}/phone/fake/codes?phone=${encodeURIComponent(phone)}`))).json()).code ?? '') : arg;
    const res = await post('check', { visit, phone: p.checkPhone ?? phone, code });
    const out = await res.json();
    log.push({ op, status: res.status, error: out.error ?? null });
    if (out.id_token) token = out.id_token;
  }
  let proof = null;
  if (token) {
    const [h, b, s] = token.split('.');
    const kid = JSON.parse(new TextDecoder().decode(fromBase64url(h))).kid;
    const jwk = (await (await handle(new Request(`${issuer}/phone/jwks`))).json()).keys.find((k) => k.kid === kid);
    const key = await crypto.subtle.importKey('jwk', { kty: jwk.kty, n: jwk.n, e: jwk.e, alg: 'RS256', ext: true }, { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' }, false, ['verify']);
    const c = claimsOf(token);
    proof = { signed: await crypto.subtle.verify('RSASSA-PKCS1-v1_5', key, fromBase64url(s), new TextEncoder().encode(`${h}.${b}`)), claims: Object.keys(c).sort(), iss: c.iss, aud: c.aud, phone: c.phone_number, event: c.event, amr: c.amr, ttl: c.exp - c.iat, authTime: c.auth_time === c.iat, sub: c.sub };
  }
  return { log, gateCalls, proof, page, js };
}

/** The production broker's sign-in for a reader whose browser says `ua` (PRONTO-448), at a provider that refuses
 * webviews as Google does (`refuses`) or not: which step its page offers ("open-in-browser" or "continue"), the link
 * it offers to the reader's own browser (Android's intent, or the copied link), and, where the page goes on, whether
 * the same tab comes back to the tenant's callback with a code that the tenant redeems for an ID token. */
export async function webviewSignIn(ua, refuses = true) {
  const tokens = new Map();
  const server = Deno.serve({ hostname: '127.0.0.1', port: 0, onListen() {} }, async (req) => {
    const code = new URLSearchParams(await req.text()).get('code');
    return Response.json({ id_token: tokens.get(code) });
  });
  try {
    const issuer = 'https://id.example.com';
    const handle = await broker({ issuer, secret: 's'.repeat(40), providers: [{ ...google(`http://127.0.0.1:${server.addr.port}/token`), refusesWebviews: refuses }] });
    const verifier = randomToken(32);
    const q = new URLSearchParams({ client_id: TENANT, provider: 'google', redirect_uri: CALLBACK, state: 'S1', response_type: 'code', scope: 'openid', code_challenge: await sha256url(verifier), code_challenge_method: 'S256', nonce: 'N1' });
    const headers = ua === null ? {} : { 'user-agent': ua };
    const page = await (await handle(new Request(`${issuer}/authorize?${q}`, { headers }))).text();
    if (/data-open-in-browser/.test(page)) {
      const link = (/data-open-in-browser href="([^"]+)"/.exec(page) ?? /data-open-in-browser readonly value="([^"]+)"/.exec(page))[1].replaceAll('&#38;', '&');
      return { step: 'open-in-browser', link, popup: /window\.open|target="_blank"/.test(page) };
    }
    const toGoogle = new URL((await handle(new Request(linkOf(page, '/authorize/continue'), { headers }))).headers.get('location'));
    tokens.set('G1', await googleToken({}, toGoogle.searchParams.get('nonce')));
    const back = new URL((await handle(new Request(`${issuer}/callback/google?code=G1&state=${encodeURIComponent(toGoogle.searchParams.get('state'))}`, { headers }))).headers.get('location'));
    const form = new URLSearchParams({ grant_type: 'authorization_code', code: back.searchParams.get('code') ?? '', client_id: TENANT, redirect_uri: CALLBACK, code_verifier: verifier });
    const { id_token } = await (await handle(new Request(`${issuer}/token`, { method: 'POST', body: form }))).json();
    return { step: 'continue', back: `${back.origin}${back.pathname}`, state: back.searchParams.get('state'), signedIn: typeof claimsOf(id_token).sub === 'string', popup: /window\.open|target="_blank"/.test(page) };
  } finally {
    await server.shutdown();
  }
}


// PRONTO-607 PR 1: the phone's numbers written once (identity/phone.cue) and what the broker reads of them, the normalisation of a typed number,
// and the channels a code leaves by.
/** What phone_spec.json holds (the file the broker reads), for the case that holds it to the CUE export. */
export const specFile = () => JSON.parse(Deno.readTextFileSync(new URL('../../identity/broker/phone_spec.json', import.meta.url)));
/** The numbers the broker took from the spec: the code's life in ms, the tries, and the resend seconds a default broker waits. */
export function specInUse() {
  return { ttlMs: CODE_TTL_MS, tries: MAX_TRIES, resend: phoneConfig((k) => ({ ...OTP_ENV })[k] ?? undefined, 'http://localhost:19000').resendSeconds, channels: PHONE_SPEC.channels, countries: PHONE_SPEC.countries };
}
/** normalizeE164 over typed numbers: [input, ...] to [normalized, ...]. */
export const normalized = (inputs, country) => inputs.map((i) => normalizeE164(i, country));
/** What the broker accepts of typed numbers (acceptedPhone with the Brazilian pattern): the normalized number, or null. */
export const accepted = (inputs) => inputs.map((i) => acceptedPhone({ pattern: '^\\+55[1-9][1-9]9[0-9]{8}$' }, i));

/** What the keys plugin's blocks (the guard, the keys paths and the scope guard) say to the door's Dapr sidecar: the lines that set the app id (`header_up`, which
 * replaces a client's own), how many bounded-auth imports, and any `header_up` that adds beside or deletes instead. */
export function keysRoute() {
  const lines = [...ROUTES, ...SCOPE];
  return {
    appId: lines.filter((l) => l.includes('dapr-app-id')).map((l) => l.trim()),
    bounded: lines.filter((l) => l.includes('import bounded-auth')).length,
    nonReplacing: lines.filter((l) => /header_up\s+[+\-?]/.test(l)).length,
  };
}

/** Every relative import (static or dynamic) of a .ts file publish.sh copies into the image that names a file publish.sh does not copy: [] when the image holds all it loads.
 * The published set is where each `cp ... "$here/<path>" ... "$work/src/<dir>/"` puts a file (the destination dir plus the basename), and an import is resolved against that
 * destination, as the image sees it. `scanned` is true only when front.ts and main.ts were among the files read, so a cp line the parser stopped seeing fails the case. */
export function unpublishedImports() {
  const root = new URL('../../identity/', import.meta.url).pathname;
  const sh = Deno.readTextFileSync(root + 'publish.sh').replace(/\\\n\s*/g, ' ');
  const source = new Map(); // destination path in the image (relative to src/) -> source path under identity/
  for (const m of sh.matchAll(/^\s*cp\s+(?:-\w+\s+)*(.*?)\s+"\$work\/src\/([^"]*)"\s*$/gm)) {
    for (const f of m[1].matchAll(/"\$here\/([^"]+)"/g)) source.set(m[2] + f[1].split('/').pop(), f[1]);
  }
  const read = [];
  const missing = [];
  for (const [dest, file] of [...source].filter(([d]) => d.endsWith('.ts'))) {
    read.push(dest);
    const text = Deno.readTextFileSync(root + file).replace(/\/\*[\s\S]*?\*\//g, '').replace(/(^|[^:\w"'`\\])\/\/.*$/gm, '$1');
    for (const m of text.matchAll(/(?:\bfrom\s+|\bimport\(\s*|^\s*import\s+)["'`](\.[^"'`]+)["'`]/gm)) {
      const target = new URL(m[1], 'file:///' + dest).pathname.slice(1);
      if (!source.has(target)) missing.push(`${dest} imports ${target}`);
    }
  }
  return { scanned: ['hydra/front.ts', 'broker/main.ts'].every((f) => read.includes(f)), read: read.sort(), missing };
}
