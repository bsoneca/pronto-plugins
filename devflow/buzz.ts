// Tells a Buzz community what the dev flow did (devflow/schema.cue #Buzz; the words are devflow/buzz.js). tell() never
// throws and never changes the caller's exit code: it says `buzz: told <event>` or `buzz: not told (<why>)`.
//   bin/pronto-devflow buzz tell <repo> <event> [key=value...]
// The `buzz` child and `sops` get only PATH, HOME, TMPDIR and LANG of the caller's environment, never the rest of it. The bot's
// key is in the child's environment (BUZZ_PRIVATE_KEY) for the one send, as the CLI reads it, so `ps -E` of that process shows it
// for that time: accepted (the key is the bot's alone, rotated by writing a new secret).
import { cmd } from "../intents/shell.ts";
import { allowedEnv, sopsSecret } from "./connect.ts";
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

/** Posts `event` to the channel the flow routes it to; the line it said. */
export async function tell(flow: Pick<DevFlow, "buzz"> | null, event: string, facts: Record<string, unknown> = {}, io: Io = {}): Promise<string> {
  const say = (why: string | null) => {
    const line = why === null ? `buzz: told ${event}` : `buzz: not told (${why})`;
    try { (io.say ?? console.log)(line); } catch { /* saying is never the failure */ }
    return line;
  };
  try {
    const run = io.run ?? cmd;
    const get = io.env ?? ((n: string) => Deno.env.get(n));
    const buzz = flow?.buzz;
    if (!buzz) return say("no buzz block");
    const channel = routeOf(buzz, event);
    if (!channel) return say("no route");
    // The key: BUZZ_PRIVATE_KEY, else the repository's SOPS secret (connect.ts, as the board's own keys are read).
    const key = get("BUZZ_PRIVATE_KEY")?.trim() || (await sopsSecret(`${io.cwd ?? Deno.cwd()}/${buzz.secret}`, { run, env: get }).then((s) => s.private_key?.trim()).catch(() => ""));
    if (!key) return say("no key");
    const peers = peersOf(buzz, event, facts);
    const mentions = peers.flatMap((p: { pubkey: string }) => ["--mention", p.pubkey]);
    const r = await run("buzz", ["messages", "send", "--channel", channel, "--content", "-", ...mentions], {
      stdin: messageOf(event, facts, peers.map((p: { name: string }) => p.name)),
      env: allowedEnv(get, { BUZZ_PRIVATE_KEY: key, BUZZ_RELAY_URL: buzz.relay }),
    });
    return say(r.ok ? null : "send failed");
  } catch (e) {
    return say(`send failed: ${String((e as Error)?.message ?? e).split("\n")[0]}`);
  }
}

if (import.meta.main) {
  const [verb, repo, event, ...kv] = Deno.args;
  if (verb !== "tell" || !repo || !event) {
    console.error("usage: pronto-devflow buzz tell <repo> <event> [key=value...]");
    Deno.exit(2);
  }
  // An argument with no `=` is no fact.
  const facts = Object.fromEntries(kv.filter((a) => a.indexOf("=") > 0).map((a) => [a.slice(0, a.indexOf("=")), a.slice(a.indexOf("=") + 1)]));
  const flow = await devflowOf(repo).catch(() => null);
  await tell(flow, event, facts, { cwd: repo });
}
