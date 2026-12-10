// Emits an app's public vault spec (vault.cue: the `vault` of the app's CUE) as a JS module, for
// the page's and the services' code to read: `deno run -A vault/emit.ts <cue dir> <out.js>`, the
// app's `generate` runs it. Public keys and the sealed fields only; a private key is refused.
const hasPrivate = (v: unknown): boolean =>
  v !== null && typeof v === "object" &&
  Object.entries(v).some(([k, x]) => /private/i.test(k) || hasPrivate(x));

/** The JS text of a spec: refuses one that holds a field naming a private key. */
export function emitJs(spec: unknown): string {
  if (hasPrivate(spec)) throw new Error("the vault spec names a private key: only public keys are emitted");
  return `// Generated from the app's CUE (vault/vault.cue): do not edit.\nexport const vault = ${JSON.stringify(spec, null, 2)};\n`;
}

if (import.meta.main) {
  const [dir, out] = Deno.args;
  if (!dir || !out) throw new Error("usage: emit.ts <cue dir> <out.js>");
  const r = await new Deno.Command(Deno.env.get("CUE") ?? "cue", {
    args: ["export", dir, "-e", "vault", "--out", "json"],
    stdout: "piped",
    stderr: "inherit",
  }).output();
  if (!r.success) Deno.exit(r.code);
  Deno.writeTextFileSync(out, emitJs(JSON.parse(new TextDecoder().decode(r.stdout))));
}
