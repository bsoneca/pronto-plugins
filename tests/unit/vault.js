// What the vault cases call (vault/vault.ts, vault/emit.ts): the vault on the three fixed keys
// below, named a, b and c in the cases. TEST-ONLY keys, generated once for these cases: they
// protect nothing and appear nowhere else.
import { kidsOf, open, rewrap, seal } from "../../vault/vault.ts";
import { emitJs } from "../../vault/emit.ts";

const TEST_ONLY_KEYS = {
  a: { kid: "test-a@1", publicKey: "p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw", privateKey: "Pv4iC0tB6uyJqkbj2b72SY0T7CL01rjlaIKDMyVUU74" },
  b: { kid: "test-b@1", publicKey: "JgWoZLT93wTOcAL8k2AxxEhSRb65aIVQljq_NQml8F4", privateKey: "f5FjgmJ5ugdsjCkppovNdheluddgc_JnLWr4uMM-DcU" },
  c: { kid: "test-c@1", publicKey: "9HjphuqfP3QZLr9hafH2rFW0SW3jAciYsJZGE7CdcEQ", privateKey: "K85b8YBhLTqHXnKY5bi_UX_Q6uQ057pZd4GxxL9pRR0" },
};
const pub = (name) => ({ kid: TEST_ONLY_KEYS[name].kid, publicKey: TEST_ONLY_KEYS[name].publicKey });
const priv = (name) => ({ kid: TEST_ONLY_KEYS[name].kid, privateKey: TEST_ONLY_KEYS[name].privateKey });
const bytes = (u8) => Array.from(u8);

export const sealTo = (names, context, plaintext) => seal({ recipients: names.map(pub), context, plaintext });
export const sealBytes = (names, context, ints) => seal({ recipients: names.map(pub), context, plaintext: Uint8Array.from(ints) });
export const openText = async (name, context, sealed) => new TextDecoder().decode(await open({ key: priv(name), context, sealed }));
export const openBytes = async (name, context, sealed) => bytes(await open({ key: priv(name), context, sealed }));
export const rewrapTo = (name, context, sealed, names) => rewrap({ key: priv(name), context, sealed, recipients: names.map(pub) });
export const kids = (sealed) => kidsOf(sealed);

// The parts of a sealed value, by position: `pv1.<n>.(<kid>.<enc>.<wrapped>)*.<iv>.<ct>`.
const partIndex = (f, part) => {
  const n = Number(f[1]);
  return { enc: 3, wrapped: 4, iv: 2 + 3 * n, ct: 3 + 3 * n }[part];
};
const B = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
// One part with its first character changed to another of the alphabet (a whole byte of it, as 6 bits are).
export const flip = (sealed, part) => {
  const f = sealed.split(".");
  const i = partIndex(f, part);
  const c = f[i][0];
  f[i] = B[(B.indexOf(c) + 16) % 64] + f[i].slice(1);
  return f.join(".");
};
export const truncate = (sealed, cut) => sealed.slice(0, sealed.length - cut);
export const dropField = (sealed) => sealed.split(".").slice(0, -1).join(".");
export const reprefix = (sealed, from, to) => to + sealed.slice(from.length);
export const differs = async (names, context, plaintext) =>
  (await sealTo(names, context, plaintext)) !== (await sealTo(names, context, plaintext));
// The same ciphertext and iv, whichever way it is wrapped.
export const sameData = (a, b) => a.split(".").slice(-2).join(".") === b.split(".").slice(-2).join(".");

export const emitted = (spec) => emitJs(spec);
export const emitRefuses = (spec) => { try { emitJs(spec); return false; } catch { return true; } };
