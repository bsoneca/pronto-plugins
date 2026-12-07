// The agents' weekly usage limit as this machine last read it (PRONTO-3334): one small JSON file under the cache folder the
// other devflow files use, `{used, resets, at}` and nothing else (no account, no token). Written whole to a temporary file and
// renamed. flow.js `usageCap` turns it into the cap `pull` and `start` obey, `usageLine` into the line `status` and `now` print.
import { usageLine, usageParse } from "./flow.js";
import type { DevFlow } from "./spec.ts";

export interface Reading { used: number; resets: string; at: string }

/** The reading's file: under `$XDG_CACHE_HOME/pronto-devflow`, one for each board project. */
export const usageFile = (flow: DevFlow) => `${Deno.env.get("XDG_CACHE_HOME") ?? `${Deno.env.get("HOME") ?? "."}/.cache`}/pronto-devflow/usage-${flow.board.workspace}-${flow.board.project.identifier}.json`;

/** The reading kept, null when there is none; a file that is unreadable or no reading is `error`, and caps nothing. */
export function readUsage(flow: DevFlow): { reading: Reading | null; error?: string } {
  const file = usageFile(flow);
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
export function writeUsage(flow: DevFlow, reading: Reading) {
  const file = usageFile(flow);
  const tmp = `${file}.${Deno.pid}.tmp`;
  Deno.mkdirSync(file.slice(0, file.lastIndexOf("/")), { recursive: true });
  Deno.writeTextFileSync(tmp, JSON.stringify(reading));
  Deno.renameSync(tmp, file);
}

/** `usage <repo> [--used <percent> --resets <time>]`: records a reading (`at` now) or prints the one kept with the cap it gives.
 * Returns the lines and the exit code: 2 for a bad value, 1 for a file that cannot be used. */
export function usageVerb(flow: DevFlow, f: Record<string, string>, now: Date): { lines: string[]; code: number } {
  if (f.used !== undefined || f.resets !== undefined) {
    const r: { reading?: Reading; error?: string } = usageParse(JSON.stringify({ used: f.used === undefined || f.used === "" || f.used === "true" ? null : Number(f.used), resets: f.resets, at: now.toISOString() }));
    if (!r.reading) return { lines: [`usage: --used <percent, 0 to 100> and --resets <time> go together (${r.error ?? ""})`], code: 2 };
    writeUsage(flow, r.reading);
    return { lines: [usageLine(r.reading, flow.usage, now) ?? `usage: recorded, but ${r.reading.resets} is already past: it counts as none`], code: 0 };
  }
  const { reading, error } = readUsage(flow);
  if (error) return { lines: [`usage: ${error}: it caps nothing`], code: 1 };
  return { lines: [usageLine(reading, flow.usage, now) ?? (reading ? "usage: the reading is past its reset time: it counts as none" : "usage: none recorded: no cap")], code: 0 };
}

