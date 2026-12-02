// status' rules, apart from what they act on (status.ts runs gh, gsutil, pronto-devflow and the post):
// each section of the message as a pure function from what its source read to lines, the message
// packed under the target's limit, and the post with Discord's one documented retry. What a project
// chooses (repos, apps, zone, target) is the project's CUE (schema.cue), never written here. The
// cases (tests/unit/status.cue) hold them.

const cut = (s, n) => (s.length > n ? s.slice(0, n) : s);

// Text a stranger wrote (a pull request's title: pronto-plugins is public), made inert in Discord's markdown: its
// formatting, masked links, mentions and headings are shown as typed.
export const esc = (s) => String(s).replace(/\s*[\r\n]+\s*/g, ' ').replace(/[\\*_~`|[\]()<>@#]/g, (c) => `\\${c}`);

// A time in a zone, as `HH:MM`, and as `dd/mm HH:MM`.
function parts(iso, zone) {
  const f = new Intl.DateTimeFormat('en-GB', { timeZone: zone, day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
  return Object.fromEntries(f.formatToParts(new Date(iso)).map((p) => [p.type, p.value]));
}
export const clock = (iso, zone) => { const p = parts(iso, zone); return `${p.hour}:${p.minute}`; };
export const stamp = (iso, zone) => { const p = parts(iso, zone); return `${p.day}/${p.month} ${p.hour}:${p.minute}`; };

// release-cron's log (`<time> <app> released|failed <sha8> (<why>)`): the last two outcomes of the app,
// each `• app HH:MM outcome sha (why)`, a line at most 160 long; none logged says so.
export function releases(app, log, zone) {
  const re = new RegExp(`^(\\S+) ${app} (released|failed) ([0-9a-f]{8})\\S*(?: \\((.*)\\))?`);
  const last = log.split('\n').map((l) => l.match(re)).filter(Boolean).slice(-2);
  if (!last.length) return [`• ${app}: none logged`];
  return last.map(([, at, outcome, sha, why]) => cut(`• ${app} ${clock(at, zone)} ${outcome} ${sha}${why ? ` (${esc(cut(why, 100))})` : ''}`, 160));
}

// The pull requests `gh pr list --json number,title,mergeStateStatus` gives, as `• repo#N state — title`.
export const prsOpen = (label, prs) => prs.map((p) => `• ${label}#${p.number} ${String(p.mergeStateStatus).toLowerCase()} — ${esc(cut(p.title, 60))}`);

// The pull requests merged after `since` (an ISO time), from `gh pr list --state merged --json number,title,mergedAt`, as `• repo#N title`.
export const prsMerged = (label, prs, since) => prs.filter((p) => p.mergedAt > since).map((p) => `• ${label}#${p.number} ${esc(cut(p.title, 70))}`);

// An app's flags document ({flags: {name: {defaultVariant, variants}}}) as {name: "on"|"off"}: the flags whose
// default is a boolean, none other.
export function flagStates(doc) {
  const out = {};
  for (const [k, v] of Object.entries(doc?.flags ?? {})) {
    const val = v?.variants?.[v.defaultVariant];
    if (typeof val === 'boolean') out[k] = val ? 'on' : 'off';
  }
  return out;
}

// What changed between two reads of every app's flags ({app: {flag: state}}): `• app flag → state` for each flag
// that is new or changed; nothing when there was no earlier read.
export function flagsChanged(prev, now) {
  if (!prev) return [];
  const out = [];
  for (const app of Object.keys(now).sort()) for (const f of Object.keys(now[app]).sort()) if (prev[app]?.[f] !== now[app][f]) out.push(`• ${app} ${f} → ${now[app][f]}`);
  return out;
}

// The flags still off, by app: `• app: a, b`, and how many.
export function flagsOff(now) {
  const lines = [];
  let n = 0;
  for (const app of Object.keys(now).sort()) {
    const off = Object.keys(now[app]).sort().filter((f) => now[app][f] === 'off');
    n += off.length;
    if (off.length) lines.push(`• ${app}: ${off.join(', ')}`);
  }
  return { n, lines };
}

// `pronto-devflow status --json` as the board's line (the slots busy of each lane and how many issues starve) and the
// pending issues, in the queue's order then the open states': `• KEY [where] title`, the title at most 110. The key's
// prefix is the board's own, read from the data.
export function board(st) {
  const none = { head: null, pending: [] };
  // A phase devflow could not read comes as {unavailable: "..."} where its data would be: the board is then unavailable, whole.
  const ok = (v) => v && typeof v === 'object' && !v.unavailable;
  if (!ok(st) || !ok(st.slots) || !ok(st.queue) || !Array.isArray(st.starving)) return none;
  const slots = Object.entries(st.slots).map(([lane, v]) => `${lane} ${v?.on?.length ?? 0}/${v?.of}`).join(', ');
  const head = `slots busy: ${slots}${st.starving.length ? ` · starving: ${st.starving.length}` : ''}`;
  const pending = [];
  const seen = new Set();
  const add = (key, where, title) => { if (!seen.has(key)) { seen.add(key); pending.push(`• ${key} [${where}] ${esc(cut(String(title), 110))}`); } };
  for (const [lane, q] of Object.entries(st.queue)) if (Array.isArray(q)) for (const i of q) if (i?.key) add(i.key, `ready ${lane}`, i.title ?? '');
  for (const state of ['Refine', 'Implementing', 'Review']) {
    const items = st.issues?.[state];
    if (!Array.isArray(items)) continue;
    for (const item of items) {
      const sp = typeof item === 'string' ? item.indexOf(' ') : -1;
      if (sp > 0) add(item.slice(0, sp), state.toLowerCase(), item.slice(sp + 1));
    }
  }
  return { head, pending };
}

// The one-minute load average of `uptime`'s line.
export const load = (uptime) => uptime.match(/load averages?: ([0-9.]+)/)?.[1] ?? '?';

const TITLES = {
  releases: '**Releases:**',
  merged: '**Merged in the last hour:**',
  flags_changed: '**Flags changed since last post:**',
  pending: '**Pending features on the board:**',
  prs_open: '**Open PRs:**',
};

// The message: the header (the title with the time, the board line and the load), then each wanted section
// as a title and its lines (`• none` when it has none), in the order asked. Packed under `limit`: the lines of
// the last section go first, then its title, then the next last, and the message ends with a line saying how many
// lines were cut. `data` is {board: {head, pending}, releases, merged, flags_changed, flags_off: {n, lines}, prs_open, load}.
export function compose({ title, now, sections, limit, data }) {
  const head = `**${title}, ${now}**\n**Board:** ${data.board?.head ?? 'unavailable'} · Mac load ${data.load ?? '?'}`;
  const blocks = [];
  for (const sec of sections) {
    if (sec === 'board' || sec === 'load') continue;
    if (sec === 'flags_off') blocks.push({ title: `**Flags still off in production (${data.flags_off?.n ?? '?'}), to switch:**`, lines: [...(data.flags_off?.lines ?? [])] });
    else if (sec === 'pending') blocks.push({ title: TITLES.pending, lines: [...(data.board?.pending ?? [])] });
    else blocks.push({ title: TITLES[sec], lines: [...(data[sec] ?? [])] });
  }
  // A section with lines trimmed away shows its title and what is left, never "none".
  const render = () => [head, ...blocks.map((b) => [b.title, ...(b.lines.length ? b.lines : b.trimmed ? [] : ['• none'])].join('\n'))].join('\n\n');
  let dropped = 0;
  const note = () => `… ${dropped} ${dropped === 1 ? 'line' : 'lines'} cut to fit ${limit} characters`;
  const full = () => (dropped ? `${render()}\n${note()}` : render());
  while (full().length > limit && blocks.length) {
    const last = blocks[blocks.length - 1];
    if (last.lines.length) { last.lines.pop(); last.trimmed = true; dropped++; } else { blocks.pop(); dropped++; }
  }
  if (full().length <= limit) return full();
  // Even the header does not fit: it is cut, and the note stays whole.
  if (!dropped) dropped = 1;
  return `${cut(render(), limit - note().length - 1)}\n${note()}`;
}

// Delivers a message and only then saves what a later message will compare with: a failed post leaves it as it was.
export async function send(doPost, save) {
  const code = await doPost();
  await save();
  return code;
}

// A secret file nobody but its owner may read (mode bits of group and others clear), as ssh asks of a key.
export const privateMode = (mode) => (mode & 0o077) === 0;

// A Discord webhook: https on discord.com's (or discordapp.com's) webhooks path. Anything else is not posted to.
export const isWebhook = (u) => /^https:\/\/(?:[a-z]+\.)?discord(?:app)?\.com\/api\/webhooks\/[0-9]+\/[A-Za-z0-9_-]+$/.test(u);

// One post of `text` to a webhook through `fetchFn`: Discord answers 429 with how long to wait (retry_after, seconds),
// which is waited for once (a documented protocol, not a retry of a failure). Mentions are never parsed and no link is unfurled (flags 4, SUPPRESS_EMBEDS). Neither the
// URL nor the response body is ever in what is thrown or returned: only the status.
export async function post(fetchFn, url, text, sleep) {
  const send = () => fetchFn(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, signal: AbortSignal.timeout(15_000), body: JSON.stringify({ content: text, allowed_mentions: { parse: [] }, flags: 4 }) });
  let r = await send();
  if (r.status === 429) {
    const wait = Number((await r.json().catch(() => ({}))).retry_after);
    await sleep(Math.min(Number.isFinite(wait) && wait > 0 ? wait : 1, 30) * 1000);
    r = await send();
  }
  if (r.status < 200 || r.status > 299) throw new Error(`the webhook answered ${r.status}`);
  return r.status;
}

// A command bounded by a deadline that holds for everything it starts: it runs in a process group of its own (perl's
// setpgrp, then exec: Deno has no way to ask for one), and at `ms` the whole group is killed (SIGKILL) and the answer
// is `timed out` without waiting for its pipes. saytw, sayt, nu, mise, deno and gh below a board read all die with it,
// so a wedged read on an hourly schedule leaves no tree behind. `pid` is the group's id. perl is on macOS and on the
// ubuntu runner.
export async function run(cmd, args, opts = {}, ms = 60_000) {
  const decode = (b) => new TextDecoder().decode(b);
  let child;
  try {
    child = new Deno.Command('/usr/bin/perl', { args: ['-e', 'setpgrp(0,0); exec @ARGV or exit 127', cmd, ...args], ...opts, stdin: 'null', stdout: 'piped', stderr: 'piped' }).spawn();
  } catch (e) {
    return { ok: false, out: '', err: String(e) };
  }
  let timer;
  const late = new Promise((r) => { timer = setTimeout(() => r(null), ms); });
  const done = child.output().catch(() => null);
  const o = await Promise.race([done, late]);
  clearTimeout(timer);
  if (!o) {
    try { Deno.kill(-child.pid, 'SIGKILL'); } catch { /* already gone */ }
    return { ok: false, out: '', err: 'timed out', pid: child.pid };
  }
  return { ok: o.success, out: decode(o.stdout).trim(), err: decode(o.stderr).trim(), pid: child.pid };
}
