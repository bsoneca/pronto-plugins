// The agents' weekly usage limit as this machine last read it (PRONTO-3334): one small JSON file under the cache folder the
// other devflow files use, `{used, resets, at}` and nothing else (no account, no token). Written whole to a temporary file and
// renamed. flow.js `usageCap` turns it into the cap `pull` and `start` obey, `usageLine` into the line `status` and `now` print.
// A named subscription (PRONTO-5153) has a reading of its own beside it, of the same shape, that caps no lane: Pronto Evolution
// reads one for each role it dispatches (evolution/experiment.js). Its name is a label the maintainer picks, never the account's.
import { usageLine, usageParse } from "./flow.js";
import type { DevFlow } from "./spec.ts";

export interface Reading { used: number; resets: string; at: string }

/** A subscription's label: lowercase letters, digits and hyphens, so no email or token fits in it; the maintainer picks it, never
 * the account's name. evolution/records.cue `#Subscription` holds the same pattern. */
export const subscriptionName = /^[a-z][a-z0-9-]{0,31}$/;

/** The reading's file: under `$XDG_CACHE_HOME/pronto-devflow`, one for each board project, and one for each of its named subscriptions. */
export const usageFile = (flow: DevFlow, subscription?: string) => {
  const base = `${Deno.env.get("XDG_CACHE_HOME") ?? `${Deno.env.get("HOME") ?? "."}/.cache`}/pronto-devflow/usage-${flow.board.workspace}-${flow.board.project.identifier}`;
  if (subscription === undefined) return `${base}.json`;
  if (!subscriptionName.test(subscription)) throw new Error("Invalid subscription");
  return `${base}/${subscription}.json`;
};

/** The reading kept, null when there is none; a file that is unreadable or no reading is `error`, and caps nothing. */
export function readUsage(flow: DevFlow, subscription?: string): { reading: Reading | null; error?: string } {
  const file = usageFile(flow, subscription);
  const name = file.slice(file.lastIndexOf("/") + 1);
  let text: string;
  try {
    text = Deno.readTextFileSync(file);
  } catch (e) {
    if (e instanceof Deno.errors.NotFound) return { reading: null };
    return { reading: null, error: `${name} cannot be read (${(e as Error).name})` };
  }
  const r = usageParse(text);
  return "reading" in r ? { reading: r.reading as Reading } : { reading: null, error: `${name} is no usage reading (${r.error})` };
}

/** Records a reading, atomically. */
export function writeUsage(flow: DevFlow, reading: Reading, subscription?: string) {
  const file = usageFile(flow, subscription);
  const tmp = `${file}.${Deno.pid}.tmp`;
  Deno.mkdirSync(file.slice(0, file.lastIndexOf("/")), { recursive: true });
  Deno.writeTextFileSync(tmp, JSON.stringify(reading));
  Deno.renameSync(tmp, file);
}

/** `10 Dec 19:00 BRT`, as flow.js's usage lines say a time. Kept here because flow.js is baked into the factory controller's image. */
function usageTime(iso: string) {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", { timeZone: "America/Sao_Paulo", hourCycle: "h23", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }).formatToParts(new Date(iso)).map((x) => [x.type, x.value]));
  return `${p.day} ${p.month} ${p.hour}:${p.minute} BRT`;
}

/** A subscription's line: its percent, reset and read times, and no cap (it caps no lane). null with no reading or one past its reset. */
function subscriptionLine(name: string, reading: Reading | null, now: Date) {
  if (!reading || !(now.getTime() < Date.parse(reading.resets))) return null;
  return `usage ${name}: ${+reading.used.toFixed(1)}% of the week, resets ${usageTime(reading.resets)}, read ${usageTime(reading.at)}`;
}

/** `usage <repo> [--subscription <name>] [--used <percent> --resets <time>]`: records a reading (`at` now) or prints the one kept,
 * the board's with the cap it gives, a subscription's with none. Returns the lines and the exit code: 2 for a bad value, 1 for a file
 * that cannot be used. */
export function usageVerb(flow: DevFlow, f: Record<string, string>, now: Date): { lines: string[]; code: number } {
  const sub = f.subscription;
  if (sub !== undefined && (sub === "true" || !subscriptionName.test(sub))) {
    return { lines: ["usage: --subscription <name> is a label of lowercase letters, digits and hyphens, never the account's name"], code: 2 };
  }
  const line = (r: Reading | null) => sub === undefined ? usageLine(r, flow.usage, now) : subscriptionLine(sub, r, now);
  if (f.used !== undefined || f.resets !== undefined) {
    const r: { reading?: Reading; error?: string } = usageParse(JSON.stringify({ used: f.used === undefined || f.used === "" || f.used === "true" ? null : Number(f.used), resets: f.resets, at: now.toISOString() }));
    if (!r.reading) return { lines: [`usage: --used <percent, 0 to 100> and --resets <time> go together (${r.error ?? ""})`], code: 2 };
    writeUsage(flow, r.reading, sub);
    return { lines: [line(r.reading) ?? `usage: recorded, but ${r.reading.resets} is already past: it counts as none`], code: 0 };
  }
  const { reading, error } = readUsage(flow, sub);
  if (error) return { lines: [`usage: ${error}: it ${sub === undefined ? "caps nothing" : "counts as none"}`], code: 1 };
  return { lines: [line(reading) ?? (reading ? "usage: the reading is past its reset time: it counts as none" : sub === undefined ? "usage: none recorded: no cap" : `usage ${sub}: none recorded`)], code: 0 };
}
