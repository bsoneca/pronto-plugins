// Tells a Buzz community what the dev flow did (devflow/schema.cue #Buzz; the words are devflow/buzz.js). tell() never
// throws and never changes the caller's exit code: it says `buzz: told <event>` or `buzz: not told (<why>)`.
//   bin/pronto-devflow buzz tell <repo> <event> [key=value...]
import { cmd } from "../intents/shell.ts";
import { messageOf, peersOf, routeOf } from "./buzz.js";
import { type DevFlow, devflowOf } from "./spec.ts";

type Run = typeof cmd;
export interface Io {
  run?: Run;
  env?: (name: string) => string | undefined;
  /** The repository the secret's path is read from. */
  cwd?: string;
  say?: (line: string) => void;
}

/** The bot's private key: BUZZ_PRIVATE_KEY, else the repository's SOPS secret opened with the age key of the Keychain item pronto-sops-age (as connect.ts reads it). */
async function keyOf(secret: string, io: Required<Io>): Promise<string | null> {
  const env = io.env("BUZZ_PRIVATE_KEY")?.trim();
  if (env) return env;
  const age = io.env("SOPS_AGE_KEY") ?? (await io.run("security", ["find-generic-password", "-s", "pronto-sops-age", "-w"]).catch(() => null))?.out.trim();
  if (!age) return null;
  const r = await io.run("sops", ["-d", "--extract", '["stringData"]["private_key"]', `${io.cwd}/${secret}`], { env: { ...Deno.env.toObject(), SOPS_AGE_KEY: age } }).catch(() => null);
  return r?.ok && r.out.trim() ? r.out.trim() : null;
}

/** Posts `event` to the channel the flow routes it to; the line it said. */
export async function tell(flow: Pick<DevFlow, "buzz"> | null, event: string, facts: Record<string, unknown> = {}, io: Io = {}): Promise<string> {
  const o: Required<Io> = { run: io.run ?? cmd, env: io.env ?? ((n) => Deno.env.get(n)), cwd: io.cwd ?? Deno.cwd(), say: io.say ?? console.log };
  const say = (why: string | null) => {
    const line = why === null ? `buzz: told ${event}` : `buzz: not told (${why})`;
    try { o.say(line); } catch { /* saying is never the failure */ }
    return line;
  };
  try {
    // deno-lint-ignore no-explicit-any
    const buzz = flow?.buzz as any;
    if (!buzz) return say("no buzz block");
    const channel = routeOf(buzz, event);
    if (!channel) return say("no route");
    const key = await keyOf(buzz.secret, o);
    if (!key) return say("no key");
    const peers = peersOf(buzz, event, facts);
    const mentions = peers.flatMap((p: { pubkey: string }) => ["--mention", p.pubkey]);
    const r = await o.run("buzz", ["messages", "send", "--channel", channel, "--content", "-", ...mentions], { stdin: messageOf(event, facts, peers.map((p: { name: string }) => p.name)), env: { ...Deno.env.toObject(), BUZZ_PRIVATE_KEY: key, BUZZ_RELAY_URL: buzz.relay } });
    return say(r.ok ? null : "send failed");
  } catch (e) {
    return say(`send failed: ${(e as Error).message.split("\n")[0]}`);
  }
}

if (import.meta.main) {
  const [verb, repo, event, ...kv] = Deno.args;
  if (verb !== "tell" || !repo || !event) {
    console.error("usage: pronto-devflow buzz tell <repo> <event> [key=value...]");
    Deno.exit(2);
  }
  const facts = Object.fromEntries(kv.map((a) => [a.slice(0, a.indexOf("=")), a.slice(a.indexOf("=") + 1)]).filter(([k]) => k));
  const flow = await devflowOf(repo).catch(() => null);
  await tell(flow, event, facts, { cwd: repo });
}
