// The broker's GitHub sign-in (identity/broker/main.ts github) against a stand-in for GitHub: its token endpoint, which checks the secret
// and the PKCE verifier and refuses in a 200, and its /user and /user/emails.
import { fromBase64url, randomToken, sha256url } from '../../identity/oidc.ts';
import { broker, github } from '../../identity/broker/main.ts';
import { pairwiseKey, pairwiseSubject } from '../../identity/broker/core.ts';

const TENANT = 'https://app.example.com';
const ISSUER = 'https://id.example.com';
const SECRET = 's'.repeat(40);
const linkOf = (html, path) => new URL([...html.matchAll(/href="([^"]+)"/g)].map((m) => m[1].replaceAll('&#38;', '&')).find((h) => h.includes(path)));

/** One sign-in by GitHub: `scope` is what the tenant asks, `verified` whether the primary address is, `code` what comes back from GitHub. */
export async function brokered({ scope = 'openid profile email', verified = true, code = 'G1' } = {}) {
  let challenge = null;
  const fake = (url, init) => {
    const { pathname } = new URL(url);
    if (pathname === '/user') return Promise.resolve(Response.json({ id: 583231, login: 'octocat', name: null, email: 'public@example.test' }));
    if (pathname === '/user/emails') return Promise.resolve(Response.json([{ email: 'other@example.test', primary: false, verified: true }, { email: 'octo@example.test', primary: true, verified }]));
    return Promise.resolve(new Response(null, { status: init ? 404 : 400 }));
  };
  const server = Deno.serve({ hostname: '127.0.0.1', port: 0, onListen() {} }, async (req) => {
    const f = new URLSearchParams(await req.text());
    const ok = f.get('code') === 'G1' && f.get('client_secret') === 'gh-secret' && (await sha256url(f.get('code_verifier') ?? '')) === challenge;
    if (!(req.headers.get('accept') ?? '').includes('application/json')) return new Response('access_token=AT1');
    return Response.json(ok ? { access_token: 'AT1' } : { error: 'bad_verification_code' });
  });
  const env = { GITHUB_CLIENT_ID: 'gh-client', GITHUB_CLIENT_SECRET: 'gh-secret', GITHUB_TOKEN_URL: `http://127.0.0.1:${server.addr.port}/token`, GITHUB_API_URL: 'https://api.github.example' };
  try {
    const handle = await broker({ issuer: ISSUER, secret: SECRET, providers: [github((k) => env[k], fake)] });
    const call = (url, init) => handle(new Request(url, init));
    const verifier = randomToken(32), redirect = `${TENANT}/auth/oidc/github/callback`;
    const q = new URLSearchParams({ client_id: TENANT, redirect_uri: redirect, response_type: 'code', scope, state: 'st', nonce: 'nn', provider: 'github', code_challenge: await sha256url(verifier), code_challenge_method: 'S256' });
    const shown = await (await call(`${ISSUER}/authorize?${q}`)).text();
    const dialog = new URL((await call(linkOf(shown, '/authorize/continue'))).headers.get('location'));
    challenge = dialog.searchParams.get('code_challenge');
    const back = await call(`${ISSUER}/callback/github?${new URLSearchParams({ code, state: dialog.searchParams.get('state') })}`);
    const landed = new URL(back.headers.get('location'));
    const asked = dialog.searchParams.get('scope');
    if (!landed.searchParams.get('code')) return { asked, refused: landed.searchParams.get('error') };
    const t = await (await call(`${ISSUER}/token`, { method: 'POST', body: new URLSearchParams({ grant_type: 'authorization_code', code: landed.searchParams.get('code'), client_id: TENANT, redirect_uri: redirect, code_verifier: verifier }) })).json();
    const c = JSON.parse(new TextDecoder().decode(fromBase64url(t.id_token.split('.')[1])));
    return { asked, byNumericId: c.sub === await pairwiseSubject(await pairwiseKey(SECRET), TENANT, 'github', '583231'), name: c.name ?? null, email: c.email ?? null };
  } finally {
    await server.shutdown();
  }
}
