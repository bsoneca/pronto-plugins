// What the pending-flags line says of a flag's cases (PRONTO-1782). Kept out of flow.js, which the controller image bakes in: the controller
// does not read the verdicts, so they are not worth a re-pin of that image.

/** The word the line gives a flag's verdict: what `pronto-flags cases --json` says a flip of it is met with (flags/live.nu `flip-verdict`, the rule
 * push's no-cases and production checks ask): `production` or `waived` where those accept it, else what the flag has instead and that push refuses;
 * `?` where the cases could not be read. */
export const casesWord = (c) => ({ production: "production", waived: "waived", "unit only": "unit only (push refuses)", "scenario only": "no production scenario (push refuses)", none: "none (push refuses)" })[c] ?? "?";

/** `list` (flow.js pendingFlags, whose `cases` is a boolean) with each flag's `cases` the verdict `apps` (as pendingFlags read them, `cases: {flag: verdict|null}`) hold for it. */
export function withVerdicts(list, apps) {
  return list.map((f) => ({ ...f, cases: apps.find((a) => a.app === f.app)?.cases?.[f.flag] ?? null }));
}

/** The line `status` and `flags` print: `pending flags: app/flag (age, cases: <production|waived|unit only (push refuses)|...>|?) | ...`, or
 * `pending flags: none` (`none new` for a report of the new ones alone), then, when `drift` has any, `; drift: app/flag live=true spec=false | ...`. */
export function pendingLine(list, fresh = false, drift = []) {
  const d = drift.length ? `; drift: ${drift.map((f) => `${f.app}/${f.flag} live=true spec=false`).join(" | ")}` : "";
  return `pending flags: ${list.length ? list.map((f) => `${f.app}/${f.flag} (${f.age}, cases: ${casesWord(f.cases)})`).join(" | ") : fresh ? "none new" : "none"}${d}`;
}
