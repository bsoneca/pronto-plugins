// What the vault cases call (vault/vault.ts, vault/emit.ts): the vault on the three fixed keys
// below, named a, b and c in the cases. TEST-ONLY keys, generated once for these cases: they
// protect nothing and appear nowhere else. They are pv1 keys, open-only now: every seal and rewrap here passes the legacy escape.
import { kidsOf, MAX_PLAINTEXT, open, rewrap, seal } from "../../vault/vault.ts";
import { emitChecked, emitJs, redact } from "../../vault/emit.ts";
import { resolveKeys } from "../../vault/keys.ts";

export const TEST_ONLY_KEYS = {
  a: { kid: "test-a@1", publicKey: "pk1.p7o7E2M5LPZ38MsLkHdJ2x7BcWhK4SpJiSx6FBJZASw", privateKey: "sk1.Pv4iC0tB6uyJqkbj2b72SY0T7CL01rjlaIKDMyVUU74" },
  b: { kid: "test-b@1", publicKey: "pk1.JgWoZLT93wTOcAL8k2AxxEhSRb65aIVQljq_NQml8F4", privateKey: "sk1.f5FjgmJ5ugdsjCkppovNdheluddgc_JnLWr4uMM-DcU" },
  c: { kid: "test-c@1", publicKey: "pk1.9HjphuqfP3QZLr9hafH2rFW0SW3jAciYsJZGE7CdcEQ", privateKey: "sk1.K85b8YBhLTqHXnKY5bi_UX_Q6uQ057pZd4GxxL9pRR0" },
};
const pub = (name) => ({ kid: TEST_ONLY_KEYS[name].kid, publicKey: TEST_ONLY_KEYS[name].publicKey });
const priv = (name) => ({ kid: TEST_ONLY_KEYS[name].kid, privateKey: TEST_ONLY_KEYS[name].privateKey });
const bytes = (u8) => Array.from(u8);

export const sealTo = (names, context, plaintext) => seal({ recipients: names.map(pub), context, plaintext, legacy: "pv1" });
export const sealBytes = (names, context, ints) => seal({ recipients: names.map(pub), context, plaintext: Uint8Array.from(ints), legacy: "pv1" });
export const openText = async (name, context, sealed) => new TextDecoder().decode(await open({ key: priv(name), context, sealed }));
export const openBytes = async (name, context, sealed) => bytes(await open({ key: priv(name), context, sealed }));
export const rewrapTo = (name, context, sealed, names) => rewrap({ key: priv(name), context, sealed, recipients: names.map(pub), legacy: "pv1" });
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

export const emitted = (spec) => emitChecked(spec);
export const emitRefusesChecked = async (spec) => { try { await emitChecked(spec); return false; } catch { return true; } };
export const emitRefuses = (spec) => { try { emitJs(spec); return false; } catch { return true; } };

// Keys of the wrong half, and sealed values altered in their header.
export const sealWithPrivate = (name, context, plaintext) => seal({ recipients: [{ kid: TEST_ONLY_KEYS[name].kid, publicKey: TEST_ONLY_KEYS[name].privateKey }], context, plaintext, legacy: "pv1" });
export const openWithPublic = (name, context, sealed) => open({ key: { kid: TEST_ONLY_KEYS[name].kid, privateKey: TEST_ONLY_KEYS[name].publicKey }, context, sealed });
export const rewrapBadRecipients = (name, context, sealed, recipients) => rewrap({ key: priv(name), context, sealed, recipients, legacy: "pv1" });
// Entries of a two-recipient value: the whole (kid, enc, wrapped) triples.
const entries = (sealed) => { const f = sealed.split("."); return { f, e: [f.slice(2, 5), f.slice(5, 8)], tail: f.slice(8) }; };
export const strip = (sealed, kidIndex) => { const { e, tail } = entries(sealed); return ["pv1", "1", ...e[1 - kidIndex], ...tail].join("."); };
export const reorder = (sealed) => { const { e, tail } = entries(sealed); return ["pv1", "2", ...e[1], ...e[0], ...tail].join("."); };
export const oversize = (n) => "pv1.1." + "a".repeat(n);
export const oversizePlaintext = (name, context) => seal({ recipients: [pub(name)], context, plaintext: new Uint8Array(MAX_PLAINTEXT + 1), legacy: "pv1" });
export const maxPlaintextWorks = async (name, context) => (await open({ key: priv(name), context, sealed: await seal({ recipients: [pub(name)], context, plaintext: new Uint8Array(MAX_PLAINTEXT), legacy: "pv1" }) })).length;
export const sealLoneSurrogate = (name, context) => seal({ recipients: [pub(name)], context: { ...context, row: "r\ud800" }, plaintext: "x", legacy: "pv1" });

// Redaction, and the emitter's own stderr: a misplaced private key never reaches a terminal or a log.
export const redacts = (text) => redact(text);
export const emitMainStderr = async (esc = "") => {
  const dir = await Deno.makeTempDir();
  const out = await Deno.makeTempFile({ suffix: ".js" });
  try {
    // cue's own error quotes the value that broke its constraint: a private key where a public one belongs.
    await Deno.writeTextFile(`${dir}/spec.cue`, `package spec\nvault: keys: "k@1": publicKey: "x${esc}sk1.TESTONLYmisplacedKeyAAAAAAAAAAAAAAAAAAAAAAAA" & =~"^pk1\\\\."\n`);
    const r = await new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", decodeURIComponent(new URL("../../vault/emit.ts", import.meta.url).pathname), dir, out],
      stdout: "piped",
      stderr: "piped",
    }).output();
    return (r.success ? "SUCCEEDED" : "FAILED") + ": " + new TextDecoder().decode(r.stderr);
  } finally {
    await Deno.remove(dir, { recursive: true });
    await Deno.remove(out);
  }
};

// resolveKeys (vault/keys.ts) on a fake run: `map` maps a ref to {key: "a"} (that test key's private half),
// {raw: text} or {fail: text}. The spec: field one is read by "mailer" (wrapped to a and b), field two by "other" (c).
const KEYS_SPEC = () => ({
  keys: Object.fromEntries(Object.values(TEST_ONLY_KEYS).map((k) => [k.kid, { publicKey: k.publicKey }])),
  keySource: { "test-a@1": "ref+vault://secret/a#k", "test-b@1": "ref+sops://vault.enc.yaml#/test-b@1", "test-c@1": "ref+sops://vault.enc.yaml#/test-c@1" },
  sealed: { one: { recipients: ["test-a@1", "test-b@1"], readers: ["mailer"] }, two: { recipients: ["test-c@1"], readers: ["other"] } },
});
// A spec with `next` and `opens`: field one is read by "mailer", wrapped to a, moving to b (next), and c is held to open older values.
const KEYS_SPEC_MOVE = () => {
  const s = KEYS_SPEC();
  s.sealed = { one: { recipients: ["test-a@1"], next: ["test-b@1"], opens: ["test-c@1"], readers: ["mailer"] } };
  return s;
};
export const resolveMove = async (reader, map) => {
  const got = await resolveKeys(KEYS_SPEC_MOVE(), reader, fakeRun(map));
  return got.map((k) => k.kid);
};
const fakeRun = (map) => (ref) => {
  const v = map[ref];
  if (!v) return Promise.reject(new Error("no such ref " + ref));
  if (v.fail !== undefined) return Promise.reject(new Error(v.fail));
  return Promise.resolve((v.key ? TEST_ONLY_KEYS[v.key].privateKey : v.raw) + "\n");
};
// The kids it returns, each with whether its private key is the test key of that name.
export const resolve = async (reader, map) => {
  const got = await resolveKeys(KEYS_SPEC(), reader, fakeRun(map));
  return got.map((k) => k.kid + (Object.values(TEST_ONLY_KEYS).some((t) => t.kid === k.kid && t.privateKey === k.privateKey) ? " ok" : " WRONG"));
};
// The emitted JS leaves where the keys are read from out.
export const emittedHasRef = async (spec) => (await emitChecked(spec)).includes("ref+");

// A spec whose source for one kid is `ref`, handed to resolveKeys unvetted: it still refuses a loose one.
export const resolveWithSource = async (ref) => {
  const spec = KEYS_SPEC();
  spec.keySource["test-c@1"] = ref;
  return (await resolveKeys(spec, "other", () => Promise.reject(new Error("vals must not be run")))).length;
};

// keys.ts as a program (its CLI), with a fake `vals` first on PATH that records how it was run. `mode`: "ok" prints the
// test key a; "fail" writes a private key to stderr and exits 1. Reports what the program did, never a key.
export const keysCli = async (mode) => {
  const root = await Deno.makeTempDir();
  const specDir = `${root}/app`;
  const bin = `${root}/bin`;
  await Deno.mkdir(specDir);
  await Deno.mkdir(bin);
  try {
    const a = TEST_ONLY_KEYS.a;
    await Deno.writeTextFile(`${specDir}/spec.cue`, `package spec\nvault: {minFormat: "pv1", keys: "${a.kid}": publicKey: "${a.publicKey}", sealed: one: {table: "t", column: "c", owner: "o", recipients: ["${a.kid}"], writers: [], readers: ["mailer"]}}\n`);
    const out = mode === "ok" ? `printf '%s\\n' '${a.privateKey}'` : `echo 'cannot decrypt ${a.privateKey}' >&2; exit 1`;
    await Deno.writeTextFile(`${bin}/vals`, `#!/bin/sh\npwd > "${root}/cwd"\necho "$@" > "${root}/args"\n${out}\n`);
    await Deno.chmod(`${bin}/vals`, 0o755);
    const r = await new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", decodeURIComponent(new URL("../../vault/keys.ts", import.meta.url).pathname), specDir, "mailer"],
      env: { PATH: `${bin}:${Deno.env.get("PATH")}` },
      stdout: "piped",
      stderr: "piped",
    }).output();
    const stdout = new TextDecoder().decode(r.stdout);
    const stderr = new TextDecoder().decode(r.stderr);
    let keys = null;
    try { keys = JSON.parse(stdout).map((k) => k.kid + (k.privateKey === a.privateKey ? " ok" : " WRONG")); } catch { /* not JSON */ }
    const read = async (f) => (await Deno.readTextFile(`${root}/${f}`).catch(() => "")).trim();
    return {
      code: r.code,
      stdoutIsOnlyTheJson: keys !== null && stdout.trim().split("\n").length === 1,
      keys,
      stderrHasKey: /sk1\.[A-Za-z0-9_-]{20}/.test(stderr),
      stderrRedacted: stderr.includes("sk?.<redacted>"),
      cwdIsTheSpecDir: (await Deno.realPath(specDir)) === (await read("cwd")),
      args: await read("args"),
    };
  } finally {
    await Deno.remove(root, { recursive: true });
  }
};
