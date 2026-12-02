// status: a project's status posted to a chat webhook, once per run. pronto-plugins' status/README.md
// says more. Run from the project's folder, where it is written:
//   deno run -A status/status.ts            post once
//   deno run -A status/status.ts --dry-run  print the message; read no secret, post nothing
//   deno run -A status/status.ts --scheduled  as the scheduler runs it: does nothing while the project's
//                                           status.schedule.enabled is false
// What it reports and where it goes is the project's `status` (status.cue, held to #Status by
// status_plugin.cue). The webhook is read at send time from the file or Keychain item the project names,
// inside this process: never on a command line, never printed, never in the dry run.
import { board, compose, flagStates, flagsChanged, flagsOff, isWebhook, load, post, prsMerged, prsOpen, releases, stamp } from "./status.js";

const decode = (b: Uint8Array) => new TextDecoder().decode(b);
const sh = (cmd: string, args: string[], opts: { cwd?: string; env?: Record<string, string> } = {}) => {
  try {
    const o = new Deno.Command(cmd, { args, ...opts, stdin: "null", stdout: "piped", stderr: "piped" }).outputSync();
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
const cue = sh(Deno.env.get("CUE") ?? "cue", ["export", "status.cue", "status_plugin.cue", "-e", "status", "--out", "json"], { cwd: appDir, env: registry ? { CUE_REGISTRY: registry } : {} });
if (!cue.ok) usage(`status.cue of ${appDir} unread: ${cue.err.split("\n")[0]}`);
const cfg = JSON.parse(cue.out);
if (scheduled && !cfg.schedule.enabled) { console.log("status: the schedule is off (status.schedule.enabled)"); Deno.exit(0); }

const json = (s: string, d: unknown) => { try { return JSON.parse(s); } catch { return d; } };
const read = (f: string) => { try { return Deno.readTextFileSync(tilde(f)); } catch { return ""; } };
const nowIso = new Date().toISOString();
const since = new Date(Date.now() - 3600_000).toISOString();
const wants = new Set<string>(cfg.sections);

const data: Record<string, unknown> = {};
if (wants.has("releases")) data.releases = cfg.apps.flatMap((a: { name: string; releaseLog: string }) => releases(a.name, read(a.releaseLog), cfg.zone));
const prs = (repo: string, state: string, fields: string) => json(sh("gh", ["pr", "list", "--repo", repo, "--state", state, "--limit", "30", "--json", fields]).out, []);
if (wants.has("prs_open")) data.prs_open = cfg.repos.flatMap((r: string) => prsOpen(r.split("/")[1], prs(r, "open", "number,title,mergeStateStatus")));
if (wants.has("merged")) data.merged = cfg.repos.flatMap((r: string) => prsMerged(prs(r, "merged", "number,title,mergedAt"), since));
if (wants.has("flags_changed") || wants.has("flags_off")) {
  const cache = `${home}/.cache/pronto/status/${appDir.split("/").pop()}`;
  Deno.mkdirSync(cache, { recursive: true });
  const prev = json(read(`${cache}/flags.json`), null);
  const now: Record<string, Record<string, string>> = {};
  for (const a of cfg.apps) if (a.flags) { const r = sh("gsutil", ["cat", a.flags]); if (r.ok) now[a.name] = flagStates(json(r.out, {})); }
  data.flags_changed = flagsChanged(prev, now);
  data.flags_off = flagsOff(now);
  // The last read is kept only from a real post, so a dry run changes nothing a later post will say.
  if (!dry && Object.keys(now).length) Deno.writeTextFileSync(`${cache}/flags.json`, JSON.stringify(now));
}
if (cfg.board && (wants.has("board") || wants.has("pending"))) {
  const r = sh("./saytw", ["--script", "tools.nu", "mise", "exec", "deno@2.5.0", "--", "bin/pronto-devflow", "status", tilde(cfg.board.repo)], { cwd: tilde(cfg.board.plugins), env: { CLOUDSDK_ACTIVE_CONFIG_NAME: "pronto" } });
  if (r.ok) data.board = board(r.out);
}
data.load = load(sh("uptime", []).out);

const message = compose({ title: "Status", now: `${stamp(nowIso, cfg.zone)} ${cfg.zoneLabel}`, sections: cfg.sections, limit: cfg.target.limit, data });
if (dry) { console.log(message); Deno.exit(0); }

const secret = cfg.target.secret;
const url = "file" in secret
  ? read(secret.file).replace(/\s+/g, "")
  : sh("security", ["find-generic-password", "-s", secret.keychain, "-w"]).out.trim();
if (!isWebhook(url)) usage("the secret does not hold a Discord webhook URL");
try {
  const code = await post(fetch, url, message, (ms: number) => new Promise((r) => setTimeout(r, ms)));
  console.log(`${stamp(nowIso, cfg.zone)} ${cfg.zoneLabel} posted ${code}`);
} catch (e) {
  console.error(`status: ${(e as Error).message.replaceAll(url, "<webhook>")}`);
  Deno.exit(1);
}
