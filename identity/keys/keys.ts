// The keys service: an account's API keys and the door's account check, for an app on a mecha whose
// auth service has neither (mecha 0.32 serves no `/auth/keys*` and no `/auth/door`). It matches the
// fork's auth service (README.md here) route for route, signs with the stack's secret and reads
// `mecha_auth.api_key` in place, so no key moves. The handlers take a `Db`, so the tests run them on
// PGlite and main.ts on Postgres.

const enc = new TextEncoder();
const dec = new TextDecoder();

/** One statement with `$n` parameters, its rows back. */
export type Query = (text: string, params?: unknown[]) => Promise<Record<string, unknown>[]>;
export type Db = { query: Query; tx<T>(fn: (q: Query) => Promise<T>): Promise<T> };

export type Config = {
  /** The stack's HS256 secret (PGRST_JWT_SECRET): the auth service's own. */
  secret: string;
  /** AUTH_API_KEYS: off, every key route answers 404. */
  keysOn: boolean;
  /** AUTH_API_KEYS_GATE, `schema.name(owner uuid) returns boolean`. */
  gate: string | null;
  /** AUTH_KEY_EXCHANGED_HOOK, `schema.name(owner uuid) returns void`. */
  hook: string | null;
  /** MECHA_DB_SCHEMA: where `app_user` is. */
  appSchema: string;
  /** MECHA_SCHEMA: where `rls_exempt` is. */
  mechaSchema: string;
};

/** The `iss` every token the stack signs carries (mecha's STACK_ISSUER): the tenancy floor admits the
 * cluster's roles only from a token naming it. */
export const STACK_ISSUER = "mecha:stack";
export const KEY_PREFIX = "pk_live_";
export const KEY_TOKEN_TTL_S = 900;
export const MAX_LIVE_KEYS = 5;
export const KEY_SCOPE = /^(read|write|machines:[a-z][a-zA-Z0-9_]{0,62})$/;
const KEY_LABEL_MAX = 64;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const PLAIN = /^[a-z_][a-z0-9_]*$/;
const NAMED = /^[a-z_][a-z0-9_]*\.[a-z_][a-z0-9_]*$/;
// Claims of `/auth/upgrade`'s tokens; a session carrying one is an upgraded session. Not `amr` or `idp`:
// in 0.32 a passkey's or a provider's session carries `amr` as any session does.
const UPGRADED = ["operation_kind", "operation_id"];
const BODY_MAX = 4096;

/** A configuration read from the environment, refusing what the fork's auth refuses at start. */
export function configFrom(env: (name: string) => string | undefined): Config {
  const secret = env("PGRST_JWT_SECRET");
  if (!secret) throw new Error("PGRST_JWT_SECRET is required");
  const raw = env("AUTH_API_KEYS") ?? "";
  if (raw !== "" && raw !== "true" && raw !== "false") throw new Error(`AUTH_API_KEYS must be true or false, not ${raw}`);
  const named = (name: string): string | null => {
    const v = env(name) ?? "";
    if (v === "") return null;
    if (!NAMED.test(v)) throw new Error(`${name} must name a function as schema.name, not ${v}`);
    return v;
  };
  const schema = (name: string, fallback: string): string => {
    const v = env(name) || fallback;
    if (!PLAIN.test(v)) throw new Error(`${name} is ${v}, not a schema name`);
    return v;
  };
  return {
    secret,
    keysOn: raw === "true",
    gate: named("AUTH_API_KEYS_GATE"),
    hook: named("AUTH_KEY_EXCHANGED_HOOK"),
    appSchema: schema("MECHA_DB_SCHEMA", "public"),
    mechaSchema: schema("MECHA_SCHEMA", "mecha"),
  };
}

// --- HS256, over WebCrypto ---

const b64u = (bytes: Uint8Array): string => {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
};
const unb64u = (text: string): Uint8Array<ArrayBuffer> => {
  const s = atob(text.replaceAll("-", "+").replaceAll("_", "/"));
  return Uint8Array.from(s, (c) => c.charCodeAt(0));
};
const hmacKey = (secret: string) => crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign", "verify"]);

export async function sign(secret: string, claims: Record<string, unknown>): Promise<string> {
  const head = b64u(enc.encode(JSON.stringify({ alg: "HS256", typ: "JWT" })));
  const body = b64u(enc.encode(JSON.stringify(claims)));
  const mac = new Uint8Array(await crypto.subtle.sign("HMAC", await hmacKey(secret), enc.encode(`${head}.${body}`)));
  return `${head}.${body}.${b64u(mac)}`;
}

/** The claims of an HS256 token of this secret, live or not, else null: the header must say HS256 and the MAC must hold. */
async function signed(secret: string, token: string): Promise<Record<string, unknown> | null> {
  const parts = token.split(".");
  if (parts.length !== 3) return null;
  try {
    const head = JSON.parse(dec.decode(unb64u(parts[0])));
    if (head?.alg !== "HS256") return null;
    if (!(await crypto.subtle.verify("HMAC", await hmacKey(secret), unb64u(parts[2]), enc.encode(`${parts[0]}.${parts[1]}`)))) return null;
    const claims = JSON.parse(dec.decode(unb64u(parts[1])));
    return typeof claims === "object" && claims !== null ? claims : null;
  } catch {
    return null;
  }
}

/** The claims of a live HS256 token of this secret, else null: the header must say HS256, the MAC must
 * hold and `exp` must be a number in the future. */
export async function verify(secret: string, token: string): Promise<Record<string, unknown> | null> {
  const claims = await signed(secret, token);
  if (claims === null || typeof claims.exp !== "number") return null;
  return claims.exp <= Math.floor(Date.now() / 1000) ? null : claims;
}

// --- Responses ---

const json = (status: number, body: unknown): Response =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
const fail = (status: number, error: string): Response => json(status, { error });
const notFound = () => fail(404, "not found");

/** The JSON object of a body of at most BODY_MAX bytes, else null: read as it arrives, never whole. */
async function readBody(req: Request): Promise<Record<string, unknown> | null> {
  try {
    const declared = Number(req.headers.get("content-length") ?? 0);
    if (!(declared <= BODY_MAX) || req.body === null) return null;
    const chunks: Uint8Array[] = [];
    let size = 0;
    for await (const chunk of req.body) {
      size += chunk.length;
      if (size > BODY_MAX) return null;
      chunks.push(chunk);
    }
    const bytes = new Uint8Array(size);
    let at = 0;
    for (const c of chunks) {
      bytes.set(c, at);
      at += c.length;
    }
    const body = JSON.parse(dec.decode(bytes));
    return typeof body === "object" && body !== null && !Array.isArray(body) ? body : null;
  } catch {
    return null;
  }
}

const hex = async (text: string): Promise<string> =>
  [...new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(text)))].map((b) => b.toString(16).padStart(2, "0")).join("");

const newKey = (): string => KEY_PREFIX + b64u(crypto.getRandomValues(new Uint8Array(32)));

/** A schema.name quoted, for a statement. configFrom holds the name to a plain `schema.name`. */
const quoted = (name: string): string => name.split(".").map((p) => `"${p}"`).join(".");

/** The statements that make the table, its owner-only reader and its exemption from the tenancy floor,
 * where absent (the fork's apiKeysSql), one a statement. Where an app's migration made it, nothing
 * changes. `mecha_auth` is the auth service's own schema: no app role reaches it. */
export const tableSql = ({ appSchema, mechaSchema }: Pick<Config, "appSchema" | "mechaSchema">): string[] => [
  "CREATE SCHEMA IF NOT EXISTS mecha_auth",
  `CREATE TABLE IF NOT EXISTS mecha_auth.api_key (
  id uuid primary key,
  owner uuid not null references "${appSchema}".app_user(id) on delete cascade,
  label text not null,
  scopes text[] not null,
  sha256 bytea not null unique,
  created_at timestamptz not null default now(),
  last_used timestamptz,
  revoked_at timestamptz
)`,
  "CREATE INDEX IF NOT EXISTS api_key_owner_live ON mecha_auth.api_key (owner) WHERE revoked_at IS NULL",
  `CREATE OR REPLACE FUNCTION mecha_auth.api_key_owner(hash bytea)
  RETURNS TABLE (id uuid, owner uuid, handle text, scopes text[])
  LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog AS $fn$
    SELECT k.id, k.owner, u.handle, k.scopes FROM mecha_auth.api_key k JOIN "${appSchema}".app_user u ON u.id = k.owner
      WHERE k.sha256 = hash AND k.revoked_at IS NULL
  $fn$`,
  "REVOKE ALL ON FUNCTION mecha_auth.api_key_owner(bytea) FROM PUBLIC",
  `DO $x$ BEGIN
  IF to_regclass('"${mechaSchema}".rls_exempt') IS NOT NULL THEN
    INSERT INTO "${mechaSchema}".rls_exempt VALUES ('mecha_auth.api_key', 'the auth service''s own table, in a schema no app role may use')
      ON CONFLICT DO NOTHING;
  END IF;
END $x$`,
];

/** Makes the table where it is not, one process at a time; nothing where keys are off. */
export async function migrate(db: Db, cfg: Config): Promise<void> {
  if (!cfg.keysOn) return;
  await db.tx(async (q) => {
    await q("select pg_advisory_xact_lock(hashtext('pronto-keys:migrate'))");
    // Where the auth service or an app's migration made the table and its reader, they stay as they are: they
    // may belong to another role, which could not replace them.
    const [have] = await q("select to_regclass('mecha_auth.api_key') is not null and to_regprocedure('mecha_auth.api_key_owner(bytea)') is not null as made");
    if (have?.made === true) return;
    for (const statement of tableSql(cfg)) await q(statement);
  });
}

// --- The handlers ---

type Claims = Record<string, unknown>;
type Subject = { claims: Claims | null } | "refused";

/** A request's subject, as the fork's auth sees it: no claims when no token was sent, refused when a
 * token was sent and is not a live app_user session of this secret. */
async function subjectOf(cfg: Config, req: Request): Promise<Subject> {
  const auth = req.headers.get("authorization");
  if (!auth) return { claims: null };
  if (!auth.startsWith("Bearer ")) return "refused";
  const claims = await verify(cfg.secret, auth.slice("Bearer ".length));
  return claims && claims.role === "app_user" ? { claims } : "refused";
}

/** A guest, in the fork's claim (`guest`) and in upstream's (`acr` "0", OpenID's level 0). */
const isGuest = (c: Claims): boolean => c.guest === true || c.acr === "0";
const isUpgraded = (c: Claims): boolean => UPGRADED.some((k) => k in c);

/** GET /auth/door (Caddy's forward_auth): always 204; the session's account in `x-pronto-account` only
 * for a live session, so a signed-out visitor, a bad or foreign token gets none and the door sends its
 * own "no account" value. */
export async function door(cfg: Config, req: Request): Promise<Response> {
  const subject = await subjectOf(cfg, req);
  const sub = subject !== "refused" && subject.claims ? subject.claims.sub : null;
  const headers = new Headers();
  if (typeof sub === "string" && /^[A-Za-z0-9_-]{1,64}$/.test(sub)) headers.set("x-pronto-account", sub);
  return new Response(null, { status: 204, headers });
}

const TOKEN_SHAPE = /^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/;
const KEYGUARD_HEADER_MAX = 8192;
const KEYGUARD_PARTS_MAX = 4;

/** GET /auth/keyguard, for the door's forward_auth first thing in the `/auth/*` and `/billing/*` handles: 403 for a key's
 * token, else 204. 0.32's auth takes any session, a key's token among them, and its rename answers a session with no
 * `kid`, so a key could make keys of its own that outlive it; billing takes a token as the account, so a key could
 * open the owner's Stripe portal. The door refuses a key's token there. What reads the token behind the door is more
 * lenient than `subjectOf` (PostgREST takes the scheme in any case, extra white space, the first of two headers joined
 * with a comma, a token past `exp` by its clock skew), so every token-shaped part of the header (split on white space and commas) is looked at, and a
 * key's token among them, however it is written, is refused. */
export async function keyguard(cfg: Config, req: Request): Promise<Response> {
  const auth = req.headers.get("authorization") ?? "";
  // The work is bounded, since every data request asks the keys service too: a token is a few hundred bytes and a request has one,
  // so a header that is longer, or holds more token-shaped parts than a person's two, is not read and is refused.
  if (auth.length > KEYGUARD_HEADER_MAX) return fail(403, "key token");
  const parts = auth.split(/[\s,]+/).filter((p) => TOKEN_SHAPE.test(p));
  if (parts.length > KEYGUARD_PARTS_MAX) return fail(403, "key token");
  for (const token of parts) {
    const claims = await signed(cfg.secret, token);
    if (claims && "kid" in claims) return fail(403, "key token");
  }
  return new Response(null, { status: 204 });
}

/** The claims of a token's payload, its signature unread: null where the payload is not a JSON object. */
function unsigned(token: string): Record<string, unknown> | null {
  try {
    const claims = JSON.parse(dec.decode(unb64u(token.split(".")[1])));
    return typeof claims === "object" && claims !== null && !Array.isArray(claims) ? claims : null;
  } catch {
    return null;
  }
}

/** GET /auth/keyscope, for the door's forward_auth first thing in the data handles: a key's token is held to its scopes
 * there, 403 when `scp` lacks `read` on a GET, HEAD or OPTIONS (the method forward_auth sends as `X-Forwarded-Method`) or
 * `write` on any other, and no method at all is a write. An RPC (the path forward_auth sends as `X-Forwarded-Uri`, `/rpc/`
 * or `/crud/rpc/`, decoded as PostgREST decodes it) runs a function that may return rows whatever the method, so it needs `read` too. No Authorization
 * header passes (204): the service behind answers it.
 * What reads the token behind the door is more lenient than `subjectOf`, so an Authorization that is not exactly
 * `Bearer <token>` (the scheme in any case; any white space; a header sent twice, joined with a comma; a header over
 * KEYGUARD_HEADER_MAX) is refused here (401), never passed unchecked. The payload is read first: a token with no `kid` is a
 * person's session and passes (204), left to PostgREST's own check of its signature, so no player depends on this
 * service's secret; only a key's token (with `kid`) has its signature checked here, and a bad one is 401. */
export async function keyscope(cfg: Config, req: Request): Promise<Response> {
  const auth = req.headers.get("authorization");
  if (auth === null) return new Response(null, { status: 204 });
  const token = auth.length > KEYGUARD_HEADER_MAX ? undefined : /^bearer\s+(\S+)\s*$/i.exec(auth)?.[1];
  if (!token || !TOKEN_SHAPE.test(token)) return fail(401, "invalid token");
  const unread = unsigned(token);
  if (unread === null || !("kid" in unread)) return new Response(null, { status: 204 });
  const claims = await signed(cfg.secret, token);
  if (claims === null || !("kid" in claims)) return fail(401, "invalid token");
  const method = (req.headers.get("x-forwarded-method") ?? "").toUpperCase();
  const reads = method === "GET" || method === "HEAD" || method === "OPTIONS";
  // PostgREST decodes the path, so `/%72pc/f` is an RPC to it: the path is judged decoded, and one that does not decode is refused.
  let path: string;
  try {
    path = decodeURIComponent((req.headers.get("x-forwarded-uri") ?? "").split("?")[0]);
  } catch {
    return fail(401, "invalid token");
  }
  const rpc = /^\/+(crud\/+)?rpc\//i.test(path);
  const need = [...(reads || rpc ? ["read"] : []), ...(reads ? [] : ["write"])];
  if (!Array.isArray(claims.scp) || !need.every((n) => (claims.scp as unknown[]).includes(n))) return fail(403, "key scope");
  return new Response(null, { status: 204 });
}

/** The caller who may hold keys: a signed-in account's own session. A key's token, an upgraded one and
 * a guest are refused, so a key never makes or revokes another. */
async function holder(cfg: Config, req: Request): Promise<{ id: string } | Response> {
  const subject = await subjectOf(cfg, req);
  if (subject === "refused" || subject.claims === null) return fail(401, "invalid token");
  const c = subject.claims;
  if (typeof c.sub !== "string" || !UUID.test(c.sub)) return fail(401, "invalid token");
  if (isGuest(c)) return fail(403, "guest");
  if (c.kid !== undefined) return fail(403, "key token");
  if (isUpgraded(c)) return fail(403, "upgraded token");
  return { id: c.sub };
}

async function allowed(cfg: Config, q: Query, owner: string): Promise<boolean> {
  if (cfg.gate === null) return true;
  const [row] = await q(`select ${quoted(cfg.gate)}($1::uuid) as on`, [owner]);
  return row?.on === true;
}

async function createKey(cfg: Config, db: Db, req: Request): Promise<Response> {
  const who = await holder(cfg, req);
  if (who instanceof Response) return who;
  if (!(await allowed(cfg, db.query, who.id))) return notFound();
  const body = await readBody(req);
  const label = body?.label;
  const scopes = body?.scopes;
  if (typeof label !== "string" || label.trim() === "" || label.length > KEY_LABEL_MAX) {
    return fail(400, `label required, at most ${KEY_LABEL_MAX} characters`);
  }
  if (!Array.isArray(scopes) || !scopes.every((s) => typeof s === "string" && KEY_SCOPE.test(s)) || !scopes.some((s) => s === "read" || s === "write")) {
    return fail(400, "scopes required: read and/or write, and machines:<name> besides");
  }
  const key = newKey();
  const hash = await hex(key);
  const made = await db.tx(async (q) => {
    // One account's creates one at a time, so two at once cannot both take the last place.
    await q("select pg_advisory_xact_lock(hashtext($1))", ["api_key:" + who.id]);
    const [n] = await q("select count(*)::int as live from mecha_auth.api_key where owner = $1 and revoked_at is null", [who.id]);
    if ((n.live as number) >= MAX_LIVE_KEYS) return null;
    // $4 is text, cast after: a `$4::jsonb` parameter is typed jsonb, and postgres.js encodes the string again.
    const [row] = await q(
      `insert into mecha_auth.api_key (id, owner, label, scopes, sha256)
       values ($1, $2, $3, array(select jsonb_array_elements_text($4::text::jsonb)), decode($5, 'hex'))
       returning id, label, scopes, created_at`,
      [crypto.randomUUID(), who.id, label, JSON.stringify([...new Set(scopes as string[])]), hash],
    );
    return row;
  });
  if (made === null) return fail(409, `at most ${MAX_LIVE_KEYS} live keys`);
  return json(201, { id: made.id, key, label: made.label, scopes: made.scopes, created_at: made.created_at });
}

async function listKeys(cfg: Config, db: Db, req: Request): Promise<Response> {
  const who = await holder(cfg, req);
  if (who instanceof Response) return who;
  if (!(await allowed(cfg, db.query, who.id))) return notFound();
  const rows = await db.query(
    `select id, label, scopes, created_at, last_used from mecha_auth.api_key
     where owner = $1 and revoked_at is null order by created_at, id`,
    [who.id],
  );
  return json(200, { keys: rows });
}

/** The caller's own live key, revoked; another's, or one already revoked, is 404. Never gated. */
async function revokeKey(cfg: Config, db: Db, req: Request, id: string): Promise<Response> {
  const who = await holder(cfg, req);
  if (who instanceof Response) return who;
  if (!UUID.test(id)) return fail(404, "no such key");
  const [row] = await db.query(
    "update mecha_auth.api_key set revoked_at = now() where id = $1 and owner = $2 and revoked_at is null returning id",
    [id, who.id],
  );
  return row ? new Response(null, { status: 204 }) : fail(404, "no such key");
}

/** POST /auth/key {key}: a live key for a user token of its owner, 15 minutes long, carrying the key's
 * id (`kid`) and scopes (`scp`). An unknown, revoked or malformed key is the same 401. */
async function exchangeKey(cfg: Config, db: Db, req: Request): Promise<Response> {
  const key = (await readBody(req))?.key;
  if (typeof key !== "string" || !key.startsWith(KEY_PREFIX) || key.length > 256) return fail(401, "invalid key");
  const [k] = await db.query("select id, owner, handle, scopes from mecha_auth.api_key_owner(decode($1, 'hex'))", [await hex(key)]);
  if (!k) return fail(401, "invalid key");
  const owner = k.owner as string;
  if (!(await allowed(cfg, db.query, owner))) return notFound();
  // The use and the hook are one transaction: a hook that throws leaves no use and issues no token.
  // A key revoked since it was read is no key: the update names a live one.
  const live = await db.tx(async (q) => {
    const [used] = await q("update mecha_auth.api_key set last_used = now() where id = $1 and revoked_at is null returning id", [k.id]);
    if (!used) return false;
    if (cfg.hook !== null) await q(`select ${quoted(cfg.hook)}($1::uuid)`, [owner]);
    return true;
  });
  if (!live) return fail(401, "invalid key");
  const token = await sign(cfg.secret, {
    role: "app_user",
    iss: STACK_ISSUER,
    sub: owner,
    handle: k.handle,
    guest: false,
    kid: k.id,
    scp: k.scopes,
    exp: Math.floor(Date.now() / 1000) + KEY_TOKEN_TTL_S,
  });
  return json(200, { token, expires_in: KEY_TOKEN_TTL_S });
}

/** The service's handler. Paths carry their `/auth` prefix. */
export function keys(cfg: Config, db: Db): (req: Request) => Promise<Response> {
  return async (req) => {
    const path = new URL(req.url).pathname;
    try {
      if (req.method === "GET" && path === "/auth/door") return await door(cfg, req);
      if (req.method === "GET" && path === "/auth/keyguard") return await keyguard(cfg, req);
      if (req.method === "GET" && path === "/auth/keyscope") return await keyscope(cfg, req);
      if (cfg.keysOn) {
        if (req.method === "POST" && path === "/auth/keys") return await createKey(cfg, db, req);
        if (req.method === "GET" && path === "/auth/keys") return await listKeys(cfg, db, req);
        const revoke = req.method === "DELETE" ? /^\/auth\/keys\/([^/]+)$/.exec(path) : null;
        if (revoke) return await revokeKey(cfg, db, req, revoke[1]);
        if (req.method === "POST" && path === "/auth/key") return await exchangeKey(cfg, db, req);
      }
      return notFound();
    } catch (e) {
      console.error(e);
      return fail(500, "internal error");
    }
  };
}
