// status' rules, apart from what they act on (status.ts runs gh, gsutil, pronto-devflow and the post):
// each section of the message as a pure function from what its source read to lines, the message
// packed under the target's limit, and the post with Discord's one documented retry. What a project
// chooses (repos, apps, zone, target) is the project's CUE (schema.cue), never written here. The
// cases (tests/unit/status.cue) hold them.

const cut = (s, n) => (s.length > n ? s.slice(0, n) : s);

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
  return last.map(([, at, outcome, sha, why]) => cut(`• ${app} ${clock(at, zone)} ${outcome} ${sha}${why ? ` (${cut(why, 100)})` : ''}`, 160));
}

// The pull requests `gh pr list --json number,title,mergeStateStatus` gives, as `• repo#N state — title`.
export const prsOpen = (label, prs) => prs.map((p) => `• ${label}#${p.number} ${String(p.mergeStateStatus).toLowerCase()} — ${cut(p.title, 60)}`);

// The pull requests merged after `since` (an ISO time), from `gh pr list --state merged --json number,title,mergedAt`.
export const prsMerged = (prs, since) => prs.filter((p) => p.mergedAt > since).map((p) => `• #${p.number} ${cut(p.title, 70)}`);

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

// `pronto-devflow status`'s output as the board's line (its slots line and the start of the starving one, which can list a hundred issues) and the pending
// issues, in the queue's order: `• PRONTO-n [where] title`, the title at most 110.
export function board(out) {
  const ls = out.split('\n');
  const slots = ls.find((l) => /^\d+ of \d+ .*slots busy/.test(l));
  const starving = ls.find((l) => /^starving:/.test(l));
  const head = slots ? cut(starving ? `${slots} · ${cut(starving, 100)}…` : slots, 300) : null;
  const pending = [];
  for (const l of ls) {
    const m = l.match(/^\s+(ready to pull, \w+|open, (?:Refine|Implementing|Review|Merged)): (.*)$/);
    if (!m) continue;
    const where = m[1].startsWith('ready') ? `ready ${m[1].split(', ')[1]}` : m[1].split(', ')[1].toLowerCase();
    for (const item of m[2].split(/; (?=PRONTO-\d+ )/)) {
      const k = item.match(/^(PRONTO-\d+) (.*)$/);
      if (k) pending.push(`• ${k[1]} [${where}] ${cut(k[2], 110)}`);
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
  for (const s of sections) {
    if (s === 'board' || s === 'load') continue;
    if (s === 'flags_off') blocks.push({ title: `**Flags still off in production (${data.flags_off?.n ?? '?'}), to switch:**`, lines: data.flags_off?.lines ?? [] });
    else if (s === 'pending') blocks.push({ title: TITLES.pending, lines: data.board?.pending ?? [] });
    else blocks.push({ title: TITLES[s], lines: data[s] ?? [] });
  }
  const render = () => [head, ...blocks.map((b) => [b.title, ...(b.lines.length ? b.lines : ['• none'])].join('\n'))].join('\n\n');
  let dropped = 0;
  const note = () => `… ${dropped} lines cut to fit ${limit} characters`;
  const fits = () => (dropped ? `${render()}\n${note()}` : render()).length <= limit;
  while (!fits() && blocks.length) {
    const last = blocks[blocks.length - 1];
    if (last.lines.length) { last.lines.pop(); dropped++; } else blocks.pop();
  }
  const text = dropped ? `${render()}\n${note()}` : render();
  return cut(text, limit);
}

// A Discord webhook: https on discord.com's (or discordapp.com's) webhooks path. Anything else is not posted to.
export const isWebhook = (u) => /^https:\/\/(?:[a-z]+\.)?discord(?:app)?\.com\/api\/webhooks\/[0-9]+\/[A-Za-z0-9_-]+$/.test(u);

// One post of `text` to a webhook through `fetchFn`: Discord answers 429 with how long to wait (retry_after, seconds),
// which is waited for once (a documented protocol, not a retry of a failure). Mentions are never parsed. Neither the
// URL nor the response body is ever in what is thrown or returned: only the status.
export async function post(fetchFn, url, text, sleep) {
  const send = () => fetchFn(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ content: text, allowed_mentions: { parse: [] } }) });
  let r = await send();
  if (r.status === 429) {
    const wait = Number((await r.json().catch(() => ({}))).retry_after);
    await sleep(Math.min(Number.isFinite(wait) && wait > 0 ? wait : 1, 30) * 1000);
    r = await send();
  }
  if (r.status < 200 || r.status > 299) throw new Error(`the webhook answered ${r.status}`);
  return r.status;
}
