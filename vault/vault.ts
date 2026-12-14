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
// pv2 (the default format, README.md): X-Wing, the X25519 + ML-KEM-768 hybrid KEM (HPKE codepoint 0x647a in
// draft-ietf-hpke-pq), from the same author as hpke-js; 0.x. mlkem is the one it resolves to, pinned too.
import { XWing } from "npm:@hpke/hybridkem-x-wing@0.7.1";
import "npm:mlkem@2.7.2";

// The context tag in the data's associated data, `pv1|app|...`, in every format: it is a tag, not a
// version, so a rewrap to pv2 keeps the iv and the ciphertext as they are. MUST NOT CHANGE, whatever the
// default format becomes: it is bound into every stored value, so a new tag makes all of them unopenable. The formats are told apart
// by the wrap's info (`pv1|kid`, `pv2|kid`) and by the KEM itself.
export const FORMAT = "pv1";
const MAX_RECIPIENTS = 64;
export const MAX_PLAINTEXT = 1 << 20;
const KID = /^[a-z0-9_-]{1,56}@\d{1,6}$/;
const B64URL = /^[A-Za-z0-9_-]*$/;
const SIZES = { wrapped: 48, iv: 12, minCt: 16 };

export type Format = "pv1" | "pv2";
interface Fmt { pk: string; sk: string; enc: number; suite: CipherSuite }
// Per format: the key prefixes, the size of the encapsulated key, and the HPKE suite that wraps the DEK.
const FORMATS: Record<Format, Fmt> = {
  pv1: { pk: "pk1.", sk: "sk1.", enc: 32, suite: new CipherSuite({ kem: new DhkemX25519HkdfSha256(), kdf: new HkdfSha256(), aead: new Aes256Gcm() }) },
  pv2: { pk: "pk2.", sk: "sk2.", enc: 1120, suite: new CipherSuite({ kem: new XWing(), kdf: new HkdfSha256(), aead: new Aes256Gcm() }) },
};
/** The HPKE ids a format wraps with (RFC 9180 / draft-ietf-hpke-pq): pv2 is KEM 0x647a, KDF 1 (HKDF-SHA256), AEAD 2 (AES-256-GCM). */
export const suiteIds = (format: Format) => {
  const s = FORMATS[format].suite;
  return { kem: s.kem.id, kdf: s.kdf.id, aead: s.aead.id };
};
const formatOf = (s: string): Format | undefined => (s === "pv1" || s === "pv2" ? s : undefined);
// A sealed string is at most 64 entries of a kid (64 chars), an encapsulated key and a wrapped key, plus the data in base64url.
const maxSealed = (f: Format) => 64 * (140 + Math.ceil(FORMATS[f].enc * 4 / 3)) + 100 + Math.ceil((MAX_PLAINTEXT + 16) * 4 / 3);

export class VaultError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "VaultError";
  }
}

/** The legacy escape: pv1 (X25519 alone, not post-quantum) is open-only, and sealing to a pk1 key needs `legacy: "pv1"`. */
export type Legacy = "pv1";
export interface Context { app: string; table: string; column: string; row: string; owner: string }
export interface Recipient { kid: string; publicKey: string }
export interface KeyPair { kid: string; publicKey: string; privateKey: string }
export interface PrivateKey { kid: string; privateKey: string }
type Bytes = Uint8Array<ArrayBuffer>;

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
function keyBytes(k: unknown, prefix: string): Bytes {
  if (typeof k !== "string" || !k.startsWith(prefix)) refuse(prefix.startsWith("pk") ? "invalid public key" : "invalid private key");
  return unb64((k as string).slice(prefix.length));
}

export async function generateKeyPair(kid: string, format: Format = "pv2"): Promise<KeyPair> {
  checkKid(kid);
  const f = FORMATS[format] ?? refuse("invalid format");
  const pair = await f.suite.kem.generateKeyPair();
  return {
    kid,
    publicKey: f.pk + b64(new Uint8Array(await f.suite.kem.serializePublicKey(pair.publicKey))),
    privateKey: f.sk + b64(new Uint8Array(await f.suite.kem.serializePrivateKey(pair.privateKey))),
  };
}

interface Target { kid: string; pk: CryptoKey }

/** Recipients checked and their keys loaded: nothing is unwrapped or sealed before this passes. The format is theirs: all pk1 or all pk2; pk1 only with `legacy: "pv1"`. */
async function prepare(recipients: Recipient[], legacy?: Legacy): Promise<{ format: Format; targets: Target[] }> {
  if (!Array.isArray(recipients) || recipients.length < 1 || recipients.length > MAX_RECIPIENTS) refuse("invalid recipients");
  const first = recipients[0]?.publicKey;
  const format = (Object.keys(FORMATS) as Format[]).find((x) => typeof first === "string" && first.startsWith(FORMATS[x].pk));
  if (!format) return refuse("invalid public key");
  if (legacy !== undefined && legacy !== "pv1") refuse("invalid legacy");
  if (format === "pv1" && legacy !== "pv1") refuse("pv1 is open-only");
  const f = FORMATS[format];
  const seen = new Set<string>();
  const targets: Target[] = [];
  for (const r of recipients) {
    checkKid(r?.kid);
    if (seen.has(r.kid)) refuse("duplicate recipient");
    seen.add(r.kid);
    if (typeof r.publicKey === "string" && !r.publicKey.startsWith(f.pk) && (Object.values(FORMATS) as Fmt[]).some((o) => r.publicKey.startsWith(o.pk))) refuse("mixed key formats");
    let pk;
    try { pk = await f.suite.kem.deserializePublicKey(keyBytes(r.publicKey, f.pk)); } catch { refuse("invalid public key"); }
    targets.push({ kid: r.kid, pk: pk! });
  }
  return { format, targets };
}

// What each wrap is bound to besides the context: the whole ordered kid list and its own kid, so an
// entry stripped, reordered or relabelled no longer opens.
const wrapAad = (a: Bytes, kids: string[]): Bytes => text.encode(new TextDecoder().decode(a) + "|" + kids.join(","));
const wrapInfo = (format: Format, kid: string): Bytes => text.encode(`${format}|${kid}`);

async function wrapTo(format: Format, targets: Target[], dek: Bytes, a: Bytes): Promise<string[]> {
  const wa = wrapAad(a, targets.map((t) => t.kid));
  const out: string[] = [];
  for (const t of targets) {
    const { enc, ct } = await FORMATS[format].suite.seal({ recipientPublicKey: t.pk, info: wrapInfo(format, t.kid) }, dek, wa);
    out.push(t.kid, b64(new Uint8Array(enc)), b64(new Uint8Array(ct)));
  }
  return out;
}

const aesKey = (dek: Bytes, use: KeyUsage) => crypto.subtle.importKey("raw", dek, "AES-GCM", false, [use]);

export async function seal(
  o: { recipients: Recipient[]; context: Context; plaintext: string | Uint8Array; legacy?: Legacy },
): Promise<string> {
  const a = aad(o.context);
  const pt = typeof o.plaintext === "string" ? text.encode(o.plaintext) : o.plaintext;
  if (!(pt instanceof Uint8Array) || pt.length > MAX_PLAINTEXT) refuse("invalid plaintext");
  const { format, targets } = await prepare(o.recipients, o.legacy);
  const dek = crypto.getRandomValues(new Uint8Array(32));
  try {
    const wraps = await wrapTo(format, targets, dek, a);
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const ct = new Uint8Array(await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: a }, await aesKey(dek, "encrypt"), pt as Bytes));
    return [format, String(targets.length), ...wraps, b64(iv), b64(ct)].join(".");
  } finally {
    dek.fill(0);
  }
}

interface Parsed { format: Format; entries: { kid: string; enc: Bytes; wrapped: Bytes }[]; iv: Bytes; ct: Bytes }

function parse(sealed: string): Parsed {
  if (typeof sealed !== "string") refuse("malformed");
  const f = sealed.split(".");
  const format = formatOf(f[0]);
  if (!format || sealed.length > maxSealed(format) || !/^[1-9]\d*$/.test(f[1] ?? "")) refuse("malformed");
  const fmt = FORMATS[format!];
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
    if (e.enc.length !== fmt.enc || e.wrapped.length !== SIZES.wrapped) refuse("malformed");
    entries.push(e);
  }
  const iv = unb64(f[2 + 3 * n]);
  const ct = unb64(f[3 + 3 * n]);
  if (iv.length !== SIZES.iv || ct.length < SIZES.minCt) refuse("malformed");
  return { format: format!, entries, iv, ct };
}

/** The kids a sealed value is wrapped to, without decrypting. */
export function kidsOf(sealed: string): string[] {
  return parse(sealed).entries.map((e) => e.kid);
}

async function unwrap(key: PrivateKey, p: Parsed, a: Bytes): Promise<Bytes> {
  const e = p.entries.find((x) => x.kid === key.kid);
  if (!e) return cannotOpen();
  const f = FORMATS[p.format];
  const sk = await f.suite.kem.deserializePrivateKey(keyBytes(key.privateKey, f.sk));
  const wa = wrapAad(a, p.entries.map((x) => x.kid));
  return new Uint8Array(await f.suite.open({ recipientKey: sk, enc: e.enc, info: wrapInfo(p.format, e.kid) }, e.wrapped, wa));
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
  o: { key: PrivateKey; context: Context; sealed: string; recipients: Recipient[]; legacy?: Legacy },
): Promise<string> {
  // The new set is judged first: what it says does not depend on whether the key opens the value.
  const { format, targets } = await prepare(o.recipients, o.legacy);
  let dek: Bytes | undefined;
  try {
    const a = aad(o.context);
    const p = parse(o.sealed);
    // pv1 to pv2 and pv2 to pv2 as a matter of course, pv1 to pv1 only with `legacy: "pv1"`; never back from pv2 (not even with legacy), which would undo what it was moved for.
    if (p.format === "pv2" && format === "pv1") refuse("no downgrade");
    dek = await unwrap(o.key, p, a);
    // The data must open under this DEK and context before it is passed on.
    const check = new Uint8Array(await crypto.subtle.decrypt({ name: "AES-GCM", iv: p.iv, additionalData: a }, await aesKey(dek, "decrypt"), p.ct));
    check.fill(0);
    const wraps = await wrapTo(format, targets, dek, a);
    return [format, String(targets.length), ...wraps, b64(p.iv), b64(p.ct)].join(".");
  } catch {
    return cannotOpen();
  } finally {
    dek?.fill(0);
  }
}
