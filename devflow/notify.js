// The dev flow's notifications, pure: the route of each event (workflow_notify.cue is the specification,
// held to this file by tests/unit/devflow_notify.cue) and the asks to the owner that are still open.
//
// TRUST BOUNDARY. On GitHub the agents and the owner are the same account, so no pull request comment can
// prove the owner said yes: the owner's yes is given in chat, never on GitHub. An ask is a comment line
// `<!-- owner-ask: <kind> <sha40> -->`. It is settled only by a line `<!-- owner-yes: <kind> <sha40> -->` that a
// session posts after the owner's yes in chat, with the next line `> <the owner's exact words>` quoting the chat.
// That marker is a RECORD of the yes, not proof of it: anything that merges code must never treat an empty
// `pending` as approval. Free text ("yes", "yes 0123abcd") settles nothing, and neither do quoted lines and code,
// so a quote-reply of an ask is no new ask, and a push (another head) leaves the old head's asks void.

/** What the owner may be asked, as the marker's kinds. Flips, the start of work and held flags are never asked. */
export const ASK_KINDS = ['held-file', 'collaborator-merge', 'node-first-apply', 'live-waived', 'pause-release', 'delete-secret', 'unpark-app', 'framework-pin'];

const ROUTES = {
  automerge: { channel: 'PR comment `<!-- automerge: key-sha8 -->`', audience: "the PR's agent", dedup: 'once per head', closedBy: 'a new head or the merge' },
  codex: { channel: 'the one Codex comment', audience: "the PR's agent", dedup: 'edited each push', closedBy: 'P1 fixed; P2 replied with its key' },
  releaseCulprit: { channel: 'PR comment and notes file, with a toast', audience: "the author's session, else the lead", dedup: 'once per culprit', closedBy: 'the fix PR merged' },
  releaseFailed: { channel: 'notes file', audience: 'the lead', dedup: 'once per run', closedBy: 'the fix-first issue' },
  criticalAlert: { channel: 'ntfy, `<display name>: <state>` only', audience: "the owner's phone", dedup: 'once per id:state', closedBy: 'none' },
  alertBug: { channel: 'board bug', audience: 'the lanes', dedup: 'once per policy and class', closedBy: 'the issue is Done' },
  buzz: { channel: 'the Buzz channel routed in devflow.cue `buzz.routes`', audience: 'the community and peer bots', dedup: 'once per hook run', closedBy: 'none' },
  stuck: { channel: 'SendMessage', audience: 'that session, else a new session', dedup: 'once per status pass', closedBy: 'a pull, a push or a move' },
  loopReport: { channel: 'chat, "Do not wait for an answer."', audience: 'the owner', dedup: 'once per pass', closedBy: 'none' },
  ownerAsk: { channel: 'chat naming the PR, its head and its diff, and the PR comment `<!-- owner-ask: <kind> <sha40> -->`', audience: 'the owner', dedup: 'once per ask and head', closedBy: "a settle marker `<!-- owner-yes: <kind> <sha40> -->` posted after the owner's yes in chat; a push voids it" },
};

/** The route of `event` (a key of workflow.notify.routes): its channel, audience, dedup key and what closes it; null for an event with none. */
export function routeFor(event) {
  return Object.hasOwn(ROUTES, event) ? { ...ROUTES[event] } : null;
}

export const OWNER_ASK_RE = /^<!--\s*owner-ask:\s*([a-z-]+)\s+([0-9a-f]{40})\s*-->$/i;
export const OWNER_YES_RE = /^<!--\s*owner-yes:\s*([a-z-]+)\s+([0-9a-f]{40})\s*-->$/i;

/** A comment's lines that are its own words: fenced code, inline code and quoted (`>`) lines taken out. A marker
 * line is then a line of its own; `lines` keep their order, `quoted` says whether the line after each one is a quote. */
export function ownLines(body) {
  const out = [];
  let fenced = false;
  const raw = String(body ?? '').split('\n');
  for (let i = 0; i < raw.length; i++) {
    const line = raw[i].trim();
    if (/^(```|~~~)/.test(line)) { fenced = !fenced; continue; }
    if (fenced || line.startsWith('>')) continue;
    if (/`/.test(line)) { const bare = line.replace(/`[^`]*`/g, ''); if (bare !== line) continue; }
    const next = (raw[i + 1] ?? '').trim();
    out.push({ line, quote: /^>\s*\S/.test(next) ? next.replace(/^>\s*/, '') : '' });
  }
  return out;
}

/** The asks for the pull request's head `headSha` (40 hex, any case; anything else throws), in the order made:
 * `{pending, settled}`, each `{kind, sha}` with the sha in lower case, a settled one also `words`, the quote that
 * followed its settle marker. `comments` are in the order posted, `{body}`; who wrote one is not read, since the
 * agents and the owner share a login. A settle marker settles only its own kind, only after its ask, and only with
 * a quote line after it; a settled ask is not asked again by a repost. A record, never proof (see the top). */
export function ownerAsksOf(comments, headSha) {
  if (!/^[0-9a-f]{40}$/i.test(String(headSha))) throw new Error(`head ${headSha}: 40 hex digits`);
  const head = String(headSha).toLowerCase();
  const pending = [];
  const settled = [];
  const has = (list, kind) => list.some((a) => a.kind === kind);
  for (const c of comments) {
    for (const { line, quote } of ownLines(c.body)) {
      let m = OWNER_ASK_RE.exec(line);
      if (m) {
        const kind = m[1].toLowerCase();
        if (ASK_KINDS.includes(kind) && m[2].toLowerCase() === head && !has(pending, kind) && !has(settled, kind)) pending.push({ kind, sha: head });
        continue;
      }
      m = OWNER_YES_RE.exec(line);
      if (!m || !quote) continue;
      const kind = m[1].toLowerCase();
      const i = pending.findIndex((a) => a.kind === kind);
      if (m[2].toLowerCase() === head && i >= 0) settled.push({ ...pending.splice(i, 1)[0], words: quote });
    }
  }
  return { pending, settled };
}
