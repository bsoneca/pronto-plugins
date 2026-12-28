// The door's Dapr guard (PRONTO-1307): no public prefix reaches a Dapr API path of its sidecar.
//   guard.ts [route] <app-dir>
// Splices a marked block into the app's docker/Caddyfile, before the first top-level `handle` of
// the site, an earlier copy of it taken out first (idempotent), and a `bind` as the first line of every
// site block (PRONTO-669). Throws where there is no anchor.
// bin/pronto-doorguard copies this file into the app, where its generate step runs it.
import { caddyfilePath } from "../common/layout.ts";

export const BEGIN = "  # doorguard:begin — no public prefix reaches a Dapr API path of its sidecar (PRONTO-1307)";
export const END = "  # doorguard:end";
/** What the engine looks for in a Caddyfile before it builds the door's image. */
export const MARKER = "# PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar";

/** The first line of every site block (PRONTO-669): the door listens on loopback unless PRONTO_DOOR_BIND says otherwise. A container
 * or pod sets it to 0.0.0.0 (a door bound to loopback is unreachable from outside it); a person testing a phone on the LAN does so by hand. */
export const BIND = "  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}";
/** A site block's opening line: at column 0, not a snippet `(name) {`, not the global options `{`, not a comment. */
export const isSite = (l: string) => /^[^\s#({}].*\{\s*$/.test(l);

// Caddy matches path_regexp on the decoded path, so `/img%2Fv1.0/...` is `/img/v1.0/...` here. The regexp is case-INsensitive:
// Go's regexp is case-sensitive, but Caddy's `handle /crud/*` matcher and its strip_prefix ignore case, so `/CRUD/v1.0/metadata`
// missed the guard and reached daprd as `/v1.0/metadata` (PRONTO-916).
/** The public prefixes whose handlers strip the prefix and proxy the rest to daprd (PRONTO-1462): the one list the guard's pattern is
 * built from, and the one the README, the node release's probes and the apps' cases are held to (guard_test.ts reads each). */
export const PREFIXES = ["crud", "img", "blobs", "electric"];
export const GUARD = `  @daprapi path_regexp daprapi (?i)^/(${PREFIXES.join("|")})/v1\\.0(-alpha1)?(/|$)`;
/** The guard's 404 body (PRONTO-1462): a probe tells the door's own 404 from PostgREST's PGRST125 (a JSON body) or a proxied one.
 * A door built before this answered an empty body; the node release's probes accept both until every pin has moved. */
export const BODY = "doorguard";

/** The door refuses a path with a dot segment (PRONTO-1521), encoded or not: the path as sent, decoded once, has a `.` or `..` segment
 * written plainly or as an encoded `.` or `/`, the escape itself encoded again to any depth (its `%` as `%25`, its letters and digits
 * as escapes of their own), and ended by a `/`, a `?`, a `#` or the end of the path. Names such as `a..b` or `.well-known`, and a `..`
 * in the query string, are not dot segments and answer as before. */
export const DOTTED =
  "  @dotted expression `{http.request.orig_uri.path}.matches('(?i)(^|/|%(25)*(2|%(25)*32)(f|%(25)*[46]6))([.]|%(25)*(2|%(25)*32)(e|%(25)*[46]5)){1,2}(/|%(25)*(2|%(25)*32)(f|%(25)*[46]6)|[?#]|$)')`";
export const BLOCK = [
  `  ${MARKER}`,
  GUARD,
  "  handle @daprapi {",
  `    respond "${BODY}" 404`,
  "  }",
  DOTTED,
  "  handle @dotted {",
  `    respond "${BODY}" 404`,
  "  }",
];

/** The Caddyfile without any earlier guard: the marked block (whatever its content, so a case-sensitive one an adopter carries is
 * replaced, not kept), and a block that has the marker comment but not the begin/end lines (taken out through the `}` that closes its
 * `handle @daprapi`). Only what lies between a block's own two ends is cut: where one end is missing it throws, naming both lines
 * (1-based, `none` for the one not found), and no other Caddy line is touched (PRONTO-1462). */
function without(lines: string[]): string[] {
  const at = (i: number) => (i < 0 ? "none" : String(i + 1));
  for (let from = lines.indexOf(BEGIN); from >= 0 || lines.includes(END); from = lines.indexOf(BEGIN)) {
    const to = from < 0 ? -1 : lines.indexOf(END, from + 1);
    const again = from < 0 || to < 0 ? -1 : lines.indexOf(BEGIN, from + 1);
    if (from < 0 || to < 0 || (again >= 0 && again < to)) {
      throw new Error(`doorguard: docker/Caddyfile has a half of the guard's block (begin at line ${at(from)}, end at line ${at(from < 0 ? lines.indexOf(END) : to)}${again >= 0 && again < to ? `, another begin at line ${at(again)}` : ""}): remove the stray marker by hand, nothing was changed`);
    }
    lines = [...lines.slice(0, from), ...lines.slice(to + 1)];
  }
  const m = lines.findIndex((l) => l.trim() === MARKER);
  if (m >= 0) {
    let handle = m + 1;
    while (handle < lines.length && !/^\s*handle @daprapi \{/.test(lines[handle]) && /^\s*(@daprapi |#)/.test(lines[handle])) handle++;
    const fail = (end: number) =>
      new Error(`doorguard: docker/Caddyfile has the guard's marker at line ${m + 1} but not the whole \`handle @daprapi { … }\` after it (its end: ${at(end)}): remove it by hand, nothing was changed`);
    if (handle >= lines.length || !/^\s*handle @daprapi \{/.test(lines[handle])) throw fail(-1);
    // The block ends at the `}` of the handle's own indentation; a line at that indentation or shallower before it is another directive's.
    const indent = lines[handle].match(/^\s*/)![0];
    let end = handle + 1;
    while (end < lines.length && lines[end] !== `${indent}}`) {
      if (lines[end].trim() !== "" && lines[end].match(/^\s*/)![0].length <= indent.length) throw fail(-1);
      end++;
    }
    if (end >= lines.length) throw fail(-1);
    lines = [...lines.slice(0, m), ...lines.slice(end + 1)];
  }
  return lines;
}

/** A site block whose opening is not the one shape `isSite` reads: all on one line (`:8080 { import app }`), or the brace on the next
 * line. The splice cannot put the bind in either, so it fails rather than leave a door on every interface. */
const oddSite = (l: string, prev: string | undefined) =>
  /^[^\s#({}].*\{.*\}\s*$/.test(l) || (l === "{" && prev !== undefined && /^[^\s#({}]/.test(prev) && !prev.endsWith("{"));

/** The Caddyfile with `bind` right after every site block's opening line, once, and no other `bind` line (a `bind 0.0.0.0` an app
 * carries is the bypass this closes: the door's address is PRONTO_DOOR_BIND's alone). Throws where there is no site block or a site
 * the splice cannot read; the engine's door check asks `caddy adapt` for the rest (an indented site). */
export function bound(caddyfile: string): string {
  const lines = caddyfile.split("\n").filter((l) => !/^\s*["'`]?bind["'`]?(\s|$)/.test(l));
  lines.forEach((l, i) => {
    if (oddSite(l, lines[i - 1])) throw new Error(`doorguard: docker/Caddyfile site \`${l}\` is on one line or has its brace on the next: write it as \`address {\` so the bind can follow it`);
  });
  if (!lines.some(isSite)) throw new Error("doorguard: docker/Caddyfile has no site block (`:{$PORT:8080} {`, `https://… {`) to bind to PRONTO_DOOR_BIND");
  const out: string[] = [];
  for (const l of lines) {
    out.push(l);
    if (isSite(l)) out.push(BIND);
  }
  return out.join("\n");
}

/** The Caddyfile with the guard before the first top-level `handle` of the `(app)` snippet every site imports (of the file, where it
 * has no such snippet), and the comments that belong to it; an earlier guard is taken out first. A handle in another snippet is no
 * anchor, and fails: pronto 1.66 writes `(sources-development)` above `(app)`, and a guard in it is missing from a released door. */
export function guarded(caddyfile: string): string {
  const lines = bound(without(caddyfile.split("\n")).join("\n")).split("\n");
  const app = lines.findIndex((l) => /^\(app\)\s*\{\s*$/.test(l));
  const close = app < 0 ? lines.length : lines.findIndex((l, i) => i > app && /^\}\s*$/.test(l));
  if (close < 0) throw new Error("doorguard: docker/Caddyfile's `(app)` snippet has no closing `}` at the start of a line, so the Dapr guard's place in it is unknown");
  const at = lines.findIndex((l, i) => i > app && i < close && /^\s*handle (\/|@)/.test(l));
  if (at < 0) throw new Error("doorguard: docker/Caddyfile has no top-level `handle /…` or `handle @…` to place the Dapr guard before");
  const opener = app < 0 ? lines.slice(0, at).findLast((l) => isSite(l) || /^\s*\([^)]*\)\s*\{/.test(l)) : undefined;
  if (opener?.trim().startsWith("(")) throw new Error(`doorguard: docker/Caddyfile has no \`(app) {\` line, and its first handle is in the snippet \`${opener.trim()}\`, which a released door may not import: write the door's snippet as \`(app) {\` at the start of a line`);
  let start = at;
  while (start > 0 && /^\s*#/.test(lines[start - 1]) && !lines[start - 1].endsWith(":end")) start--;
  return [...lines.slice(0, start), BEGIN, ...BLOCK, END, ...lines.slice(start)].join("\n");
}

/** Whether a Caddyfile carries the guard as it is now written: a case-sensitive guard is a bypass and does not count. */
export const has = (caddyfile: string) => caddyfile.includes(MARKER) && caddyfile.includes(GUARD);

/** Whether every site block of a Caddyfile opens with the bind and no other line binds (the engine's door check asks caddy itself). */
export function hasBind(caddyfile: string): boolean {
  const lines = caddyfile.split("\n");
  return lines.every((l, i) => !isSite(l) || lines[i + 1] === BIND) && lines.every((l) => l === BIND || !/^\s*["'`]?bind["'`]?(\s|$)/.test(l));
}

/**
 * Replaces a file's text in one rename: a reader (a gate beside a stack's generate) never sees it half-written, and a write
 * that fails leaves the old file whole. The new text goes to a file in a new private folder beside the old one (a name nobody
 * can have planted a link at) that starts as a copy of the old file (so it keeps its mode), then takes its place; the folder is
 * removed on every path. A link to a file is followed as a write through it would: the file it names is replaced.
 */
async function replace(path: string, text: string) {
  const to = await Deno.realPath(path);
  const dir = await Deno.makeTempDir({ dir: to.slice(0, to.lastIndexOf("/")), prefix: ".door." });
  try {
    const tmp = `${dir}/new`;
    await Deno.copyFile(to, tmp);
    await Deno.writeTextFile(tmp, text);
    await Deno.rename(tmp, to);
  } finally {
    await Deno.remove(dir, { recursive: true }).catch(() => {});
  }
}

/** Puts the guard into the app's docker/Caddyfile, written only when its text changes. */
export async function route(app: string) {
  const path = caddyfilePath(app);
  const held = await Deno.readTextFile(path);
  const text = guarded(held);
  if (text !== held) await replace(path, text);
}

if (import.meta.main) {
  const args = Deno.args.filter((a) => a !== "route");
  if (args.length !== 1) throw new Error("usage: guard.ts [route] <app-dir>");
  await route(args[0].replace(/\/$/, ""));
}
