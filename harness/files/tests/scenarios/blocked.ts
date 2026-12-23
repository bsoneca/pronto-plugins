// What a `block` step refused, kept for each aborted request (its method, its full address and its body), and what a `blocked` step asks of it.
// A refused top-level navigation (a provider's sign-in) commits the browser's error page, so the page, its links and its
// address are gone a moment after the press: a step that reads the page then races the replacement (it wins on an idle
// machine and loses on a loaded one). The request is the one thing that stays: it carried what the page chose, in its
// address (a navigation) or in its body (a post the page made with its work saved).

// What was refused. The body may hold a credential: it stays in memory, is only tested against a pattern, and is never printed.
export type Refused = { method: string; url: string; body: string | null };

// The part of a route the handler uses.
export type Refusable = { request(): { url(): string; method(): string; postData(): string | null }; abort(reason: string): Promise<void> };

// The handler of a `block` step: the request is kept before it is refused, so a step that polls sees it as soon as the page has left.
// It is registered on the browser context and outlives a tab, which starts its actor's list anew (a `revisit`), so it asks for the
// list at each request instead of holding the one it was given.
export const refuse = (seen: () => Refused[]) => (route: Refusable): Promise<void> => {
  const r = route.request();
  seen().push({ method: r.method(), url: r.url(), body: r.postData() });
  return route.abort("blockedbyclient").catch(() => {});
};

// Whether a refused request has this path in its path and the pattern in its path and query, or in its body: each is tested alone,
// so no pattern holds across the join of the two. Also what was refused at that path, for a failure to say (`until`'s pair): its
// method, path and query, and "body not shown" where it had a body, never the body. Strict: nothing refused, or nothing refused
// that matches, does not hold.
export function blockedHolds(refused: Refused[], path: string, matches: string): [boolean, string[]] {
  const re = new RegExp(matches);
  const at = refused.map((r) => ({ ...r, u: new URL(r.url) })).filter((r) => r.u.pathname.includes(path));
  return [
    at.some((r) => re.test(r.u.pathname + r.u.search) || (r.body !== null && re.test(r.body))),
    at.map((r) => `${r.method} ${r.u.pathname}${r.u.search}${r.body ? " (body not shown)" : ""}`),
  ];
}
