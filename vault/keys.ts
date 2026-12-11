// Reads the private keys a reader needs, from the secret store the spec names (vault.cue `keySource`):
//   deno run --allow-run=cue,vals --allow-read --allow-env vault/keys.ts <cue dir> <reader>
// prints `[{"kid": ..., "privateKey": ...}]` on stdout and nothing else there. The default run is
// `vals get <ref>` (github.com/helmfile/vals); nothing here is tied to one platform. Only the kids of
// sealed fields the reader reads are resolved. Each value must be a private key that pairs with the
// kid's public key in the spec. An error names the kid and the ref, never a value.
import { open, type PrivateKey, seal } from "./vault.ts";
import { exportSpec, redact } from "./emit.ts";

/** Reads one reference: the secret's text. */
export type Run = (ref: string) => Promise<string>;

interface Spec {
  keys: Record<string, { publicKey: string }>;
  keySource?: Record<string, string>;
  sealed: Record<string, { recipients: string[]; readers: string[] }>;
}

const PROBE = { app: "keys", table: "probe", column: "probe", row: "probe", owner: "probe" };
const message = (e: unknown) => redact(e instanceof Error ? e.message : String(e));

/** The default run: `vals get <ref>`, its stderr redacted. */
export const valsRun: Run = async (ref) => {
  const r = await new Deno.Command("vals", { args: ["get", ref], stdout: "piped", stderr: "piped" }).output();
  if (!r.success) throw new Error(redact(new TextDecoder().decode(r.stderr)).trim() || `vals exited ${r.code}`);
  return new TextDecoder().decode(r.stdout);
};

/** The private keys of every kid that a sealed field `reader` reads is wrapped to. */
export async function resolveKeys(spec: Spec, reader: string, run: Run): Promise<PrivateKey[]> {
  const kids = new Set<string>();
  for (const s of Object.values(spec.sealed ?? {})) {
    if (s.readers.includes(reader)) for (const k of s.recipients) kids.add(k);
  }
  const out: PrivateKey[] = [];
  for (const kid of [...kids].sort()) {
    const publicKey = spec.keys[kid]?.publicKey;
    const ref = spec.keySource?.[kid] ?? `ref+sops://vault.enc.yaml#/${kid}`;
    if (!publicKey) throw new Error(`key ${kid}: not in the spec's keys`);
    let value: string;
    try {
      value = (await run(ref)).trim();
    } catch (e) {
      throw new Error(`key ${kid}: cannot read ${ref}: ${message(e)}`);
    }
    if (!/^sk\d+\.[A-Za-z0-9_-]+$/.test(value)) throw new Error(`key ${kid}: ${ref} does not hold a private key`);
    const key = { kid, privateKey: value };
    try {
      const sealed = await seal({ recipients: [{ kid, publicKey }], context: PROBE, plaintext: "probe" });
      await open({ key, context: PROBE, sealed });
    } catch {
      throw new Error(`key ${kid}: the private key at ${ref} does not match its public key`);
    }
    out.push(key);
  }
  return out;
}

if (import.meta.main) {
  const [dir, reader] = Deno.args;
  if (!dir || !reader) throw new Error("usage: keys.ts <cue dir> <reader>");
  try {
    const keys = await resolveKeys(await exportSpec(dir) as Spec, reader, valsRun);
    console.log(JSON.stringify(keys));
  } catch (e) {
    console.error(message(e));
    Deno.exit(1);
  }
}
