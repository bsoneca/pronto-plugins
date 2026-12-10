// pronto-vault: public-key envelope encryption of app data (README.md). A value is encrypted with a
// fresh random key (the DEK) under AES-256-GCM; the DEK is wrapped to every recipient's public key
// with HPKE (RFC 9180, base mode, DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, AES-256-GCM). Writing
// needs only public keys. Both HPKE and the AEAD come from hpke-js and WebCrypto: nothing here
// implements a primitive. Runs on Deno and, with the two imports below mapped to the same npm
// packages, on Node: it touches only WebCrypto and Uint8Array.
// @hpke/common is the one both packages resolve to; pinned too, and vault/deno.lock holds the hashes.
import "npm:@hpke/common@1.13.0";
import { Aes256Gcm, CipherSuite, HkdfSha256 } from "npm:@hpke/core@1.10.1";
import { DhkemX25519HkdfSha256 } from "npm:@hpke/dhkem-x25519@1.8.1";

export const FORMAT = "pv1";
const MAX_RECIPIENTS = 64;
export const MAX_PLAINTEXT = 1 << 20;
// A sealed string is at most 64 entries of a kid (64 chars) and two keys, plus the data in base64url.
const MAX_SEALED = 64 * 200 + 100 + Math.ceil((MAX_PLAINTEXT + 16) * 4 / 3);
const KID = /^[a-z0-9_-]{1,56}@\d{1,6}$/;
const B64URL = /^[A-Za-z0-9_-]*$/;
const SIZES = { enc: 32, wrapped: 48, iv: 12, minCt: 16 };

export class VaultError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "VaultError";
  }
}

export interface Context { app: string; table: string; column: string; row: string; owner: string }
export interface Recipient { kid: string; publicKey: string }
export interface KeyPair { kid: string; publicKey: string; privateKey: string }
export interface PrivateKey { kid: string; privateKey: string }
type Bytes = Uint8Array<ArrayBuffer>;

const suite = new CipherSuite({ kem: new DhkemX25519HkdfSha256(), kdf: new HkdfSha256(), aead: new Aes256Gcm() });
const text = new TextEncoder();
const refuse = (m: string): never => { throw new VaultError(m); };
const cannotOpen = (): never => refuse("cannot open");

export function b64(bytes: Uint8Array): string {
  let s = "";
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}
export function unb64(s: string): Bytes {
  if (!B64URL.test(s) || s.length % 4 === 1) throw new VaultError("malformed");
  const bin = atob(s.replaceAll("-", "+").replaceAll("_", "/") + "=".repeat((4 - (s.length % 4)) % 4));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  // Only the canonical spelling: one value, one string.
  if (b64(out) !== s) throw new VaultError("malformed");
  return out;
}

function checkKid(kid: unknown): string {
  if (typeof kid !== "string" || !KID.test(kid)) refuse("invalid kid");
  return kid as string;
}

/** The bytes both the data and the wrapped key are bound to: `pv1|app|table|column|row|owner`. */
export function aad(c: Context): Bytes {
  const parts = [c?.app, c?.table, c?.column, c?.row, c?.owner];
  for (const p of parts) if (typeof p !== "string" || p === "" || p.includes("|") || !p.isWellFormed()) refuse("invalid context");
  return text.encode([FORMAT, ...parts].join("|"));
}

// A key says which half it is: `pk1.` a public key, `sk1.` a private one. A private key handed
// where a public one is expected (or the reverse) is refused, never used.
const PK = "pk1.";
const SK = "sk1.";
function keyBytes(k: unknown, prefix: string): Bytes {
  if (typeof k !== "string" || !k.startsWith(prefix)) refuse(prefix === PK ? "invalid public key" : "invalid private key");
  return unb64((k as string).slice(prefix.length));
}

export async function generateKeyPair(kid: string): Promise<KeyPair> {
  checkKid(kid);
  const pair = await suite.kem.generateKeyPair();
  return {
    kid,
    publicKey: PK + b64(new Uint8Array(await suite.kem.serializePublicKey(pair.publicKey))),
    privateKey: SK + b64(new Uint8Array(await suite.kem.serializePrivateKey(pair.privateKey))),
  };
}

interface Target { kid: string; pk: CryptoKey }

/** Recipients checked and their keys loaded: nothing is unwrapped or sealed before this passes. */
async function prepare(recipients: Recipient[]): Promise<Target[]> {
  if (!Array.isArray(recipients) || recipients.length < 1 || recipients.length > MAX_RECIPIENTS) refuse("invalid recipients");
  const seen = new Set<string>();
  const out: Target[] = [];
  for (const r of recipients) {
    checkKid(r?.kid);
    if (seen.has(r.kid)) refuse("duplicate recipient");
    seen.add(r.kid);
    let pk;
    try { pk = await suite.kem.deserializePublicKey(keyBytes(r.publicKey, PK)); } catch { refuse("invalid public key"); }
    out.push({ kid: r.kid, pk: pk! });
  }
  return out;
}

// What each wrap is bound to besides the context: the whole ordered kid list and its own kid, so an
// entry stripped, reordered or relabelled no longer opens.
const wrapAad = (a: Bytes, kids: string[]): Bytes => text.encode(new TextDecoder().decode(a) + "|" + kids.join(","));
const wrapInfo = (kid: string): Bytes => text.encode(`${FORMAT}|${kid}`);

async function wrapTo(targets: Target[], dek: Bytes, a: Bytes): Promise<string[]> {
  const wa = wrapAad(a, targets.map((t) => t.kid));
  const out: string[] = [];
  for (const t of targets) {
    const { enc, ct } = await suite.seal({ recipientPublicKey: t.pk, info: wrapInfo(t.kid) }, dek, wa);
    out.push(t.kid, b64(new Uint8Array(enc)), b64(new Uint8Array(ct)));
  }
  return out;
}

const aesKey = (dek: Bytes, use: KeyUsage) => crypto.subtle.importKey("raw", dek, "AES-GCM", false, [use]);

export async function seal(
  o: { recipients: Recipient[]; context: Context; plaintext: string | Uint8Array },
): Promise<string> {
  const a = aad(o.context);
  const pt = typeof o.plaintext === "string" ? text.encode(o.plaintext) : o.plaintext;
  if (!(pt instanceof Uint8Array) || pt.length > MAX_PLAINTEXT) refuse("invalid plaintext");
  const targets = await prepare(o.recipients);
  const dek = crypto.getRandomValues(new Uint8Array(32));
  try {
    const wraps = await wrapTo(targets, dek, a);
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: a }, await aesKey(dek, "encrypt"), pt as Bytes));
    return [FORMAT, String(targets.length), ...wraps, b64(iv), b64(ct)].join(".");
  } finally {
    dek.fill(0);
  }
}

interface Parsed { entries: { kid: string; enc: Bytes; wrapped: Bytes }[]; iv: Bytes; ct: Bytes }

function parse(sealed: string): Parsed {
  if (typeof sealed !== "string" || sealed.length > MAX_SEALED) refuse("malformed");
  const f = sealed.split(".");
  if (f[0] !== FORMAT || !/^[1-9]\d*$/.test(f[1] ?? "")) refuse("malformed");
  const n = Number(f[1]);
  if (n > MAX_RECIPIENTS || f.length !== 2 + 3 * n + 2) refuse("malformed");
  const entries = [];
  const seen = new Set<string>();
  for (let i = 0; i < n; i++) {
    const [kid, enc, wrapped] = [f[2 + 3 * i], f[3 + 3 * i], f[4 + 3 * i]];
    if (!KID.test(kid)) refuse("malformed");
    if (seen.has(kid)) refuse("malformed");
    seen.add(kid);
    const e = { kid, enc: unb64(enc), wrapped: unb64(wrapped) };
    if (e.enc.length !== SIZES.enc || e.wrapped.length !== SIZES.wrapped) refuse("malformed");
    entries.push(e);
  }
  const iv = unb64(f[2 + 3 * n]);
  const ct = unb64(f[3 + 3 * n]);
  if (iv.length !== SIZES.iv || ct.length < SIZES.minCt) refuse("malformed");
  return { entries, iv, ct };
}

/** The kids a sealed value is wrapped to, without decrypting. */
export function kidsOf(sealed: string): string[] {
  return parse(sealed).entries.map((e) => e.kid);
}

async function unwrap(key: PrivateKey, p: Parsed, a: Bytes): Promise<Bytes> {
  const e = p.entries.find((x) => x.kid === key.kid);
  if (!e) return cannotOpen();
  const sk = await suite.kem.deserializePrivateKey(keyBytes(key.privateKey, SK));
  const wa = wrapAad(a, p.entries.map((x) => x.kid));
  return new Uint8Array(await suite.open({ recipientKey: sk, enc: e.enc, info: wrapInfo(e.kid) }, e.wrapped, wa));
}

/** Every failure, whatever its cause, is the same error: it tells an attacker nothing. */
export async function open(o: { key: PrivateKey; context: Context; sealed: string }): Promise<Uint8Array> {
  let dek: Bytes | undefined;
  try {
    const a = aad(o.context);
    const p = parse(o.sealed);
    dek = await unwrap(o.key, p, a);
    return new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: p.iv, additionalData: a }, await aesKey(dek, "decrypt"), p.ct));
  } catch {
    return cannotOpen();
  } finally {
    dek?.fill(0);
  }
}

/** The same DEK, iv and ciphertext, wrapped to a new set of recipients: rotation without re-encrypting the data. */
export async function rewrap(
  o: { key: PrivateKey; context: Context; sealed: string; recipients: Recipient[] },
): Promise<string> {
  // The new set is judged first: what it says does not depend on whether the key opens the value.
  const targets = await prepare(o.recipients);
  let dek: Bytes | undefined;
  try {
    const a = aad(o.context);
    const p = parse(o.sealed);
    dek = await unwrap(o.key, p, a);
    // The data must open under this DEK and context before it is passed on.
    const check = new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: p.iv, additionalData: a }, await aesKey(dek, "decrypt"), p.ct));
    check.fill(0);
    const wraps = await wrapTo(targets, dek, a);
    return [FORMAT, String(targets.length), ...wraps, b64(p.iv), b64(p.ct)].join(".");
  } catch {
    return cannotOpen();
  } finally {
    dek?.fill(0);
  }
}
