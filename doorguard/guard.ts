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
export const GUARD = "  @daprapi path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)";
export const BLOCK = [
  `  ${MARKER}`,
  GUARD,
  "  handle @daprapi {",
  "    respond 404",
  "  }",
];

/** The Caddyfile without any earlier guard: the marked block (whatever its content, so a case-sensitive one an adopter carries is
 * replaced, not kept), and a block that has the marker comment but not the begin/end lines (taken out through the `}` that closes its
 * `handle @daprapi`). */
function without(lines: string[]): string[] {
  const from = lines.indexOf(BEGIN), to = lines.indexOf(END);
  if (from >= 0 && to > from) lines = [...lines.slice(0, from), ...lines.slice(to + 1)];
  const m = lines.findIndex((l) => l.trim() === MARKER);
  if (m >= 0) {
    let end = m + 1;
    while (end < lines.length && !/^\s*handle @daprapi \{/.test(lines[end]) && /^\s*(@daprapi |#)/.test(lines[end])) end++;
    if (end < lines.length && /^\s*handle @daprapi \{/.test(lines[end])) {
      while (end < lines.length && lines[end] !== "  }") end++;
      lines = [...lines.slice(0, m), ...lines.slice(end + 1)];
    }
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

/** The Caddyfile with the guard before its first top-level `handle`, and the comments that
 * belong to it; an earlier guard is taken out first. */
export function guarded(caddyfile: string): string {
  const lines = without(bound(caddyfile).split("\n"));
  const at = lines.findIndex((l) => /^\s*handle (\/|@)/.test(l));
  if (at < 0) throw new Error("doorguard: docker/Caddyfile has no top-level `handle /…` or `handle @…` to place the Dapr guard before");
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
