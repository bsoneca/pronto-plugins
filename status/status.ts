// status: a project's status posted to a chat webhook, once per run. pronto-plugins' status/README.md
// says more. Run from the project's folder, where it is written:
//   deno run -A status/status.ts            post once
//   deno run -A status/status.ts --dry-run  print the message; read no secret, post nothing
//   deno run -A status/status.ts --scheduled  as the scheduler runs it: does nothing while the project's
//                                           status.schedule.enabled is false
// What it reports and where it goes is the project's `status` (status.cue, held to #Status by
// status_plugin.cue). The webhook is read at send time from the file or Keychain item the project names,
// inside this process: never on a command line, never printed, never in the dry run.
import { board, compose, flagStates, flagsChanged, flagsOff, isWebhook, load, post, privateMode, prsMerged, prsOpen, releases, send, stamp } from "./status.js";

const decode = (b: Uint8Array) => new TextDecoder().decode(b);
// Every command is bounded: a hung gh, gsutil or board read ends after a minute and counts as unavailable.
const sh = async (cmd: string, args: string[], opts: { cwd?: string; env?: Record<string, string> } = {}) => {
  try {
    const o = await new Deno.Command(cmd, { args, ...opts, stdin: "null", stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(60_000) }).output();
    return { ok: o.success, out: decode(o.stdout).trim(), err: decode(o.stderr).trim() };
  } catch (e) {
    return { ok: false, out: "", err: String(e) };
  }
};
const usage = (m: string): never => { console.error(`status: ${m}`); Deno.exit(2); };

const flagsArgs = Deno.args;
const dry = flagsArgs.includes("--dry-run");
const scheduled = flagsArgs.includes("--scheduled");
const bad = flagsArgs.find((a) => !["--dry-run", "--scheduled"].includes(a));
if (bad) usage(`unknown argument ${bad}`);

const appDir = Deno.realPathSync(new URL("../", import.meta.url).pathname);
const home = Deno.env.get("HOME")!;
const tilde = (p: string) => p.replace(/^~(?=\/|$)/, home);

const registry = (() => { try { return Deno.readTextFileSync(`${appDir}/.mise.toml`).match(/^CUE_REGISTRY\s*=\s*['"]([^'"]+)['"]/m)?.[1]; } catch { return undefined; } })();
const cue = await sh(Deno.env.get("CUE") ?? "cue", ["export", "status.cue", "status_plugin.cue", "-e", "status", "--out", "json"], { cwd: appDir, env: registry ? { CUE_REGISTRY: registry } : {} });
if (!cue.ok) usage(`status.cue of ${appDir} unread: ${cue.err.split("\n")[0]}`);
const cfg = JSON.parse(cue.out);
if (scheduled && !cfg.schedule.enabled) { console.log("status: the schedule is off (status.schedule.enabled)"); Deno.exit(0); }

// deno-lint-ignore no-explicit-any
const json = (s: string, d: unknown): any => { try { return JSON.parse(s); } catch { return d; } };
const read = (f: string) => { try { return Deno.readTextFileSync(tilde(f)); } catch { return ""; } };
const nowIso = new Date().toISOString();
const since = new Date(Date.now() - 3600_000).toISOString();
const wants = new Set<string>(cfg.sections);

const data: Record<string, unknown> = {};
if (wants.has("releases")) data.releases = cfg.apps.flatMap((a: { name: string; releaseLog: string }) => releases(a.name, read(a.releaseLog), cfg.zone));
const prs = async (repo: string, state: string, fields: string) => json((await sh("gh", ["pr", "list", "--repo", repo, "--state", state, "--limit", "30", "--json", fields])).out, []);
if (wants.has("prs_open")) data.prs_open = (await Promise.all(cfg.repos.map(async (r: string) => prsOpen(r.split("/")[1], await prs(r, "open", "number,title,mergeStateStatus"))))).flat();
if (wants.has("merged")) data.merged = (await Promise.all(cfg.repos.map(async (r: string) => prsMerged(r.split("/")[1], await prs(r, "merged", "number,title,mergedAt"), since)))).flat();
let saveFlags = () => {};
if (wants.has("flags_changed") || wants.has("flags_off")) {
  const cache = `${home}/.cache/pronto/status/${appDir.split("/").pop()}`;
  const prev = json(read(`${cache}/flags.json`), null);
  const now: Record<string, Record<string, string>> = {};
  for (const a of cfg.apps) if (a.flags) { const r = await sh("gsutil", ["cat", a.flags]); if (r.ok) now[a.name] = flagStates(json(r.out, {})) as Record<string, string>; }
  data.flags_changed = flagsChanged(prev, now);
  data.flags_off = flagsOff(now);
  // The last read is kept only after a post went through (below): a failed post says the same changes next time, a dry run changes nothing.
  if (Object.keys(now).length) saveFlags = () => { Deno.mkdirSync(cache, { recursive: true }); Deno.writeTextFileSync(`${cache}/flags.json`, JSON.stringify(now)); };
}
if (cfg.board && (wants.has("board") || wants.has("pending"))) {
  const r = await sh("./saytw", ["--script", "tools.nu", "mise", "exec", "deno@2.5.0", "--", "bin/pronto-devflow", "status", tilde(cfg.board.repo), "--json"], { cwd: tilde(cfg.board.plugins), env: { CLOUDSDK_ACTIVE_CONFIG_NAME: "pronto" } });
  // The board exits 1 when it has pull requests nobody drives, so its exit is not its answer. Its JSON is what stdout holds from its first `{` line (the launcher may print its own lines before it).
  const at = r.out.search(/^\{/m);
  const st = at >= 0 ? json(r.out.slice(at), null) : null;
  if (st) data.board = board(st);
}
data.load = load((await sh("uptime", [])).out);

const message = compose({ title: "Status", now: `${stamp(nowIso, cfg.zone)} ${cfg.zoneLabel}`, sections: cfg.sections, limit: cfg.target.limit, data });
if (dry) { console.log(message); Deno.exit(0); }

const secret = cfg.target.secret;
let url: string;
if ("file" in secret) {
  const f = tilde(secret.file);
  let mode: number | null = null;
  try { mode = Deno.statSync(f).mode; } catch { /* unreadable: said below */ }
  if (mode !== null && !privateMode(mode)) usage(`${secret.file} is readable by others: chmod 600 it`);
  url = read(f).replace(/\s+/g, "");
} else {
  url = (await sh("/usr/bin/security", ["find-generic-password", "-s", secret.keychain, "-w"])).out.trim();
}
if (!isWebhook(url)) usage("the secret does not hold a Discord webhook URL");
try {
  const code = await send(() => post(fetch, url, message, (ms: number) => new Promise((r) => setTimeout(r, ms))), saveFlags);
  console.log(`${stamp(nowIso, cfg.zone)} ${cfg.zoneLabel} posted ${code}`);
} catch (e) {
  console.error(`status: ${(e as Error).message.replaceAll(url, "<webhook>")}`);
  Deno.exit(1);
}
