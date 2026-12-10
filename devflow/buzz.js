// What the dev flow tells a Buzz community, pure: the channel an event is posted to (devflow/schema.cue #Buzz)
// and the words of the post. devflow/buzz.ts sends it. The post is a short line of facts, never a pull request's
// body, never a mention (the bot mentions nobody), never a time in UTC.

/** The most a post may hold. */
export const MAX = 500;

/** The channel UUID `buzz.routes[event]` names, or null: no buzz block, no route for the event. */
export function routeOf(buzz, event) {
  const name = buzz?.routes && Object.hasOwn(buzz.routes, event) ? buzz.routes[event] : null;
  return name && buzz.channels && Object.hasOwn(buzz.channels, name) ? buzz.channels[name] : null;
}

/** The peers an `upstreamPr` is handed to: those whose `handles` hold the owner of the PR's repository (`facts.repo`, owner/name); none for any other event. */
export function peersOf(buzz, event, facts = {}) {
  if (event !== 'upstreamPr') return [];
  const owner = String(facts?.repo ?? '').split('/')[0].toLowerCase();
  return owner ? (buzz?.peers ?? []).filter((p) => (p.handles ?? []).some((h) => String(h).toLowerCase() === owner)) : [];
}

/** The pubkeys `tell` mentions: those of `peersOf`. */
export function mentionsOf(buzz, event, facts = {}) {
  return peersOf(buzz, event, facts).map((p) => p.pubkey);
}

/** What each event is called in a post: one for every `#BuzzEvent` (held by a unit case). */
export const WORDS = {
  upstreamPr: 'Upstream PR open',
  prOpened: 'PR opened',
  prMerged: 'PR merged',
  prClosed: 'PR closed',
  released: 'Released',
  flipped: 'Flag on',
  rolledback: 'Flag rolled back',
  alertBug: 'Alert bug filed',
};

/** The events of `events` that have no words. */
export function unworded(events) {
  return events.filter((e) => !Object.hasOwn(WORDS, e));
}

/** `text` that cannot mention anyone or format a post: NFKC-normalised (a fullwidth `@` or `:` is the plain one first), bidi and zero-width
 * characters taken out, `@` written `‹at›` (a character with no NFKC mapping back), `nostr:` in any case written `nostr·`, a bare
 * npub1, nprofile1, nsec1, note1, nevent1 or naddr1 broken after its prefix, markdown characters escaped, and a line break a space. */
export function plain(text) {
  return String(text ?? '')
    .normalize('NFKC')
    .replace(/[\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u2069\uFEFF]/g, '')
    .replace(/@/g, '‹at›')
    .replace(/nostr\s*:/gi, 'nostr·')
    .replace(/\b(npub|nprofile|nsec|note|nevent|naddr)1(?=[a-z0-9])/gi, '$1·1')
    .replace(/[\\[\]()!<>`*_#|~]/g, '\\$&')
    .replace(/\s+/g, ' ')
    .trim();
}

/** An instant as `HH:MM BRT` (America/Sao_Paulo); '' for none or a bad one. */
export function brt(at) {
  const d = new Date(at ?? NaN);
  if (Number.isNaN(d.getTime())) return '';
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-GB', { timeZone: 'America/Sao_Paulo', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).formatToParts(d).map((x) => [x.type, x.value]));
  return `${p.hour}:${p.minute} BRT`;
}

/** The post for `event` from `facts` ({key, title, repo, n, state, app, flag, commit, at}; any may be absent; a `body` is ignored):
 * the event and its key and title, then what is known, at most MAX code points. `names` are the peers mentioned (peersOf's; the schema
 * bounds a name to 32 of [A-Za-z0-9_-]): each is written `@name` after the rest, the only `@` a post holds. */
export function messageOf(event, facts = {}, names = []) {
  const f = facts ?? {};
  const ref = f.repo ? `${f.repo}${f.n ? `#${f.n}` : ''}` : '';
  const head = [WORDS[event] ?? event, f.key, f.title ? `- ${f.title}` : ''].filter(Boolean).join(' ');
  const rest = [ref, f.state, f.app, f.flag ? `flag ${f.flag}` : '', f.commit ? String(f.commit).slice(0, 7) : '', brt(f.at)].filter(Boolean);
  const tail = names.map((n) => ` @${String(n).replace(/[^A-Za-z0-9_-]/g, '').slice(0, 32)}`).join('');
  const text = [...plain([head, ...rest].join(' · '))];
  const room = MAX - [...tail].length;
  return (text.length <= room ? text.join('') : `${text.slice(0, room - 1).join('')}…`) + tail;
}
