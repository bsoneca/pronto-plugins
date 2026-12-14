// Emits an app's public vault spec (vault.cue: the `vault` of the app's CUE) as a JS module, for
// the page's and the services' code to read: `deno run -A vault/emit.ts <cue dir> <out.js>`, the
// app's `generate` runs it. Public keys and the sealed fields only. The spec is held to #Vault
// whether or not the app wrote `#Vault &` (its definitions are closed, so an extra field such as a
// private key is an error), and a private key (`sk1.`) anywhere in a value is refused.
// A private key is `sk<n>.<base64url>`, matched anywhere in a string and in object keys; the word
// boundary keeps a word that merely ends in "sk" (`risk1.x`) from matching.
const PRIVATE = /(?<![A-Za-z0-9_-])sk\d+\.[A-Za-z0-9_-]+/;

/** `text` with every private key in it replaced, for anything that reaches a log or a terminal. */
export function redact(text: string): string {
  // No word boundary here, unlike hasPrivate: cue prints an escape literally (`\nsk1.…`), so the
  // key follows a letter. Over-redacting a word that ends in "sk1." is fine.
  return text.replace(/sk\d+\.[A-Za-z0-9_-]+/g, "sk?.<redacted>");
}

const hasPrivate = (v: unknown): boolean =>
  typeof v === "string"
    ? PRIVATE.test(v)
    : v !== null && typeof v === "object" && Object.entries(v).some(([k, x]) => PRIVATE.test(k) || hasPrivate(x));

// An own `__proto__` key, at any depth, is refused: JSON.parse makes one, and a reader that copies it onto an object changes its prototype.
const hasProto = (v: unknown): boolean =>
  v !== null && typeof v === "object" &&
  (Object.prototype.hasOwnProperty.call(v, "__proto__") || Object.values(v).some(hasProto));

/** The JS text of a spec: refuses one that holds a private key. */
export function emitJs(spec: unknown): string {
  if (hasPrivate(spec)) throw new Error("the vault spec holds a private key: only public keys are emitted");
  if (hasProto(spec)) throw new Error("the vault spec has a __proto__ key");
  // Where the keys are read from (keySource) is for vault/keys.ts, not for the page or the services.
  const { keySource: _keySource, ...rest } = spec as Record<string, unknown>;
  // minFormat, and each field's next and opens, are public and go out as written; a spec that left minFormat out gets #Vault's default.
  const pub = { ...rest, minFormat: rest.minFormat ?? "pv2" };
  return `// Generated from the app's CUE (vault/vault.cue): do not edit.\nexport const vault = ${JSON.stringify(pub, null, 2)};\n`;
}

const cueBin = () => Deno.env.get("CUE") ?? "cue";

const vaultDir = () => decodeURIComponent(new URL("./", import.meta.url).pathname);

/** Vets a spec against #Vault (vault.cue), as `#Vault & vault`; throws, with cue's complaint redacted, if it does not meet it. */
export async function vetSpec(spec: unknown): Promise<void> {
  const file = await Deno.makeTempFile({ suffix: ".json" });
  try {
    await Deno.writeTextFile(file, JSON.stringify(spec));
    const r = await new Deno.Command(cueBin(), {
      args: ["vet", "-c", "-d", "#Vault", ".", file],
      cwd: vaultDir(),
      stdout: "piped",
      stderr: "piped",
    }).output();
    if (!r.success) throw new Error("the vault spec does not meet #Vault:\n" + redact(new TextDecoder().decode(r.stderr)));
  } finally {
    await Deno.remove(file);
  }
}

/** emitJs, after the spec is vetted against #Vault (vault.cue), as `#Vault & vault`. */
export async function emitChecked(spec: unknown): Promise<string> {
  const js = emitJs(spec);
  await vetSpec(spec);
  return js;
}

/** The two patterns a key source must match and must not (vault.cue `refRules`), read from CUE so they are written once. */
export async function refRules(): Promise<{ allow: RegExp; deny: RegExp }> {
  const r = await new Deno.Command(cueBin(), { args: ["export", ".", "-e", "refRules", "--out", "json"], cwd: vaultDir(), stdout: "piped", stderr: "piped" }).output();
  if (!r.success) throw new Error("cue export failed:\n" + redact(new TextDecoder().decode(r.stderr)));
  const j = JSON.parse(new TextDecoder().decode(r.stdout));
  return { allow: new RegExp(j.allow), deny: new RegExp(j.deny) };
}

/** The `vault` of the CUE in `dir`, as JSON. cue's stderr can quote a value, so it is redacted, never inherited. */
export async function exportSpec(dir: string): Promise<unknown> {
  const r = await new Deno.Command(cueBin(), {
    // From inside `dir`, so a temp or absolute directory is a package path too ("." is).
    args: ["export", ".", "-e", "vault", "--out", "json"],
    cwd: dir,
    stdout: "piped",
    stderr: "piped",
  }).output();
  if (!r.success) throw new Error("cue export failed:\n" + redact(new TextDecoder().decode(r.stderr)));
  return JSON.parse(new TextDecoder().decode(r.stdout));
}

if (import.meta.main) {
  const [dir, out] = Deno.args;
  if (!dir || !out) throw new Error("usage: emit.ts <cue dir> <out.js>");
  Deno.writeTextFileSync(out, await emitChecked(await exportSpec(dir)));
}
