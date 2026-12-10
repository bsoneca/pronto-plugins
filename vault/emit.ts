// Emits an app's public vault spec (vault.cue: the `vault` of the app's CUE) as a JS module, for
// the page's and the services' code to read: `deno run -A vault/emit.ts <cue dir> <out.js>`, the
// app's `generate` runs it. Public keys and the sealed fields only. The spec is held to #Vault
// whether or not the app wrote `#Vault &` (its definitions are closed, so an extra field such as a
// private key is an error), and a private key (`sk1.`) anywhere in a value is refused.
const hasPrivate = (v: unknown): boolean =>
  typeof v === "string" ? /^sk1\./.test(v) : v !== null && typeof v === "object" && Object.values(v).some(hasPrivate);

/** The JS text of a spec: refuses one that holds a private key. */
export function emitJs(spec: unknown): string {
  if (hasPrivate(spec)) throw new Error("the vault spec holds a private key: only public keys are emitted");
  return `// Generated from the app's CUE (vault/vault.cue): do not edit.\nexport const vault = ${JSON.stringify(spec, null, 2)};\n`;
}

const cueBin = () => Deno.env.get("CUE") ?? "cue";

/** emitJs, after the spec is vetted against #Vault (vault.cue), as `#Vault & vault`. */
export async function emitChecked(spec: unknown): Promise<string> {
  const js = emitJs(spec);
  const file = await Deno.makeTempFile({ suffix: ".json" });
  try {
    await Deno.writeTextFile(file, JSON.stringify(spec));
    const r = await new Deno.Command(cueBin(), {
      args: ["vet", "-c", "-d", "#Vault", ".", file],
      cwd: decodeURIComponent(new URL("./", import.meta.url).pathname),
      stdout: "piped",
      stderr: "piped",
    }).output();
    if (!r.success) throw new Error("the vault spec does not meet #Vault:\n" + new TextDecoder().decode(r.stderr));
  } finally {
    await Deno.remove(file);
  }
  return js;
}

if (import.meta.main) {
  const [dir, out] = Deno.args;
  if (!dir || !out) throw new Error("usage: emit.ts <cue dir> <out.js>");
  const r = await new Deno.Command(cueBin(), {
    args: ["export", dir, "-e", "vault", "--out", "json"],
    stdout: "piped",
    stderr: "inherit",
  }).output();
  if (!r.success) Deno.exit(r.code);
  Deno.writeTextFileSync(out, await emitChecked(JSON.parse(new TextDecoder().decode(r.stdout))));
}
