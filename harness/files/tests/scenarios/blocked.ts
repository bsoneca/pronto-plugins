// What a `block` step refused, kept as the full address of each aborted request, and what a `blocked` step asks of it.
// A refused top-level navigation (a provider's sign-in) commits the browser's error page, so the page, its links and its
// address are gone a moment after the press: a step that reads the page then races the replacement (it wins on an idle
// machine and loses on a loaded one). The request is the one thing that stays: it carried the address the page chose.

// The part of a route the handler uses.
export type Refusable = { request(): { url(): string }; abort(reason: string): Promise<void> };

// The handler of a `block` step: the address is kept before the request is refused, so a step that polls sees it as soon as the page has left.
// It is registered on the browser context and outlives a tab, which starts its actor's list anew (a `revisit`), so it asks for the
// list at each request instead of holding the one it was given.
export const refuse = (seen: () => string[]) => (route: Refusable): Promise<void> => {
  seen().push(route.request().url());
  return route.abort("blockedbyclient").catch(() => {});
};

// Whether a refused request has this path in its path and this pattern in its path and query, with what was refused at that path
// for a failure to say (`until`'s pair). Strict: nothing refused, or nothing refused that matches, does not hold.
export function blockedHolds(urls: string[], path: string, matches: string): [boolean, string[]] {
  const re = new RegExp(matches);
  const at = urls.map((u) => new URL(u)).filter((u) => u.pathname.includes(path)).map((u) => u.pathname + u.search);
  return [at.some((u) => re.test(u)), at];
}
