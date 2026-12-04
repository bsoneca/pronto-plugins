// The dev flow's notifications, pure: the route of each event (workflow_notify.cue is the specification,
// held to this file by tests/unit/devflow_notify.cue) and the owner's pending asks. An ask is a pull request
// comment carrying `<!-- owner-ask: <kind> <sha8> -->`; it is pending until a later comment of the owner says
// yes for its sha8, and an ask for another head is void: a push needs a new one.

/** What the owner may be asked, as the marker's kinds. Flips, the start of work and held flags are never asked. */
export const ASK_KINDS = ['held-file', 'collaborator-merge', 'node-first-apply', 'live-waived', 'pause-release', 'delete-secret', 'unpark-app', 'framework-pin'];

const ROUTES = {
  automerge: { channel: 'PR comment `<!-- automerge: key-sha8 -->`', audience: "the PR's agent", dedup: 'once per head', closedBy: 'a new head or the merge' },
  codex: { channel: 'the one Codex comment', audience: "the PR's agent", dedup: 'edited each push', closedBy: 'P1 fixed; P2 replied with its key' },
  releaseCulprit: { channel: 'PR comment and notes file, with a toast', audience: "the author's session, else the lead", dedup: 'once per culprit', closedBy: 'the fix PR merged' },
  releaseFailed: { channel: 'notes file', audience: 'the lead', dedup: 'once per run', closedBy: 'the fix-first issue' },
  criticalAlert: { channel: 'ntfy, `<display name>: <state>` only', audience: "the owner's phone", dedup: 'once per id:state', closedBy: 'none' },
  alertBug: { channel: 'board bug', audience: 'the lanes', dedup: 'once per policy and class', closedBy: 'the issue is Done' },
  stuck: { channel: 'SendMessage', audience: 'that session, else a new session', dedup: 'once per status pass', closedBy: 'a pull, a push or a move' },
  loopReport: { channel: 'chat, "Do not wait for an answer."', audience: 'the owner', dedup: 'once per pass', closedBy: 'none' },
  ownerAsk: { channel: 'chat naming the PR, its head and its diff, and the PR comment `<!-- owner-ask: <kind> <sha8> -->`', audience: 'the owner', dedup: 'once per ask and head', closedBy: "the owner's yes for that head; a push voids it" },
};

/** The route of `event` (a key of workflow.notify.routes): its channel, audience, dedup key and what closes it; null for an event with none. */
export function routeFor(event) {
  return Object.hasOwn(ROUTES, event) ? { ...ROUTES[event] } : null;
}

const MARKER = /<!--\s*owner-ask:\s*([a-z-]+)\s+([0-9a-f]{8})\s*-->/g;

/** The asks still pending for the pull request's head `headSha`, in the order they were made: `[{kind, sha8}]`.
 * `comments` are in the order posted, `{owner, body}`, `owner` true for the owner's. An ask carries the marker, in a
 * comment that is not the owner's, with a known kind and the head's first 8 characters; a later owner comment that
 * says yes and names that sha8 settles it, for good (the same ask posted again is not asked twice). */
export function ownerAsksOf(comments, headSha) {
  const head = String(headSha).slice(0, 8).toLowerCase();
  const pending = [];
  const settled = new Set();
  for (const c of comments) {
    const body = String(c.body ?? '');
    if (c.owner === true) {
      if (!/\byes\b/i.test(body)) continue;
      for (let i = pending.length - 1; i >= 0; i--) {
        if (body.toLowerCase().includes(pending[i].sha8)) {
          settled.add(`${pending[i].kind} ${pending[i].sha8}`);
          pending.splice(i, 1);
        }
      }
      continue;
    }
    for (const m of body.matchAll(MARKER)) {
      const [, kind, sha8] = m;
      if (!ASK_KINDS.includes(kind) || sha8 !== head || settled.has(`${kind} ${sha8}`)) continue;
      if (!pending.some((p) => p.kind === kind && p.sha8 === sha8)) pending.push({ kind, sha8 });
    }
  }
  return pending;
}
